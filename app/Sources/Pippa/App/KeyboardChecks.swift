import AppKit
import PDFKit
import PippaCore
import PiRPC
import SwiftUI

/// Also run by `Pippa --check-approvals`: ⌘K, "@", "/", what goes along with a question and where it may go, deleting
/// with Undo on disk, export, and the keys through the real chat window. Invented data in a temporary folder; the window
/// stays off screen, no Pi starts, and nothing of the person's is read.
@MainActor
enum KeyboardChecks {
    static func run() async -> Int32 {
        var failures: Int32 = 0
        func check(_ ok: Bool, _ name: String) {
            print("\(ok ? "PASS" : "FAIL") keyboard: \(name)")
            if !ok { failures += 1 }
        }
        let settings = SettingsModel.shared, saved = (settings.inferenceSettings, settings.activeDestination)
        settings.showForSnapshot(InferenceSettings())
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("pippa-keyboard-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { settings.showForSnapshot(saved.0, destination: saved.1); try? FileManager.default.removeItem(at: root) }
        goesWhere(check)
        await review(check, root)
        await references(check)
        await asksNothing(check, root)
        await island(check, root)
        await deleting(check, root)
        await undoing(check, root)
        await cannotHold(check, root)
        export(check, root)
        pasting(check)
        names(check)
        await folders(check, root)
        facts(check, root)
        await sessions(check, root)
        await guards(check, root)
        await islandFollowUps(check, root)
        await selectedText(check, root)
        await words(check, root)
        await speed(check, root)
        await window(check)
        return failures == 0 ? 0 : 1
    }

    static var sample: [Conversation] {
        func conversation(_ id: String, _ title: String, _ days: Double, _ messages: [ChatMessage]) -> Conversation {
            Conversation(id: id, title: title, updated: Date().addingTimeInterval(-days * 86_400 - 60), messages: messages)
        }
        return [
            conversation("k1", "Nebenkosten 2025", 0, [ChatMessage(role: .user, text: "Wann ist die Nachzahlung fällig?"), ChatMessage(role: .assistant, text: "Am 31. Oktober 2026.")]),
            conversation("k2", "Zahnarzt", 1, [ChatMessage(role: .user, text: "Termin?"), ChatMessage(role: .assistant, text: "Am Donnerstag um 9 Uhr.")]),
            conversation("k3", "Urlaub an der Ostsee", 2, [ChatMessage(role: .user, text: "Was brauchen wir?"), ChatMessage(role: .assistant, text: "Sonnencreme und die Überweisung für das Hotel.")]),
            conversation("k4", "Elternabend", 3, [ChatMessage(role: .user, text: "Wann?"), ChatMessage(role: .assistant, text: "Um 19:30 Uhr.")]),
        ]
    }

    static let mail = Mention(kind: .mail, title: "Nebenkostenabrechnung 2025", detail: "Hausverwaltung Berger",
                                      open: ["tool": "mcp__pippa__mail_read", "message_id": "SECRET-ID@example.test"])
    /// An online AI without Mac access; its address leads nowhere, and there is no key for it.
    static let online = InferenceSettings(policy: .customAlways, connection: ModelConnection(
        provider: .compatible, endpoint: URL(string: "https://llm.example.invalid/v1"), modelID: "m-fixture"))

    /// A chat of its own in a folder of its own. Nothing it sends reaches Pi.
    static func chat(_ root: URL, _ name: String, trash: @escaping @Sendable (URL) throws -> Void = { _ in }) async -> ChatModel {
        let folder = root.appendingPathComponent(name, isDirectory: true)
        let chat = ChatModel(store: ConversationStore(folder: folder.appendingPathComponent("conversations", isDirectory: true),
                                                      sessions: folder.appendingPathComponent("pi-sessions", isDirectory: true), trash: trash))
        chat.startForCheck = { _, _, _ in }
        for _ in 0..<200 where !chat.isLoaded { try? await Task.sleep(for: .milliseconds(10)) }
        return chat
    }

    // MARK: Where it may go

    private static func goesWhere(_ check: (Bool, String) -> Void) {
        let skill = SkillUse(name: "brief-verstehen", title: "Einfach erklären")
        let cases: [(String, QuestionContext)] = [("a mail picked with @", QuestionContext(mentions: [mail])), ("a quote", QuestionContext(quotes: ["Am 31. Oktober."])),
                                                  ("both and a skill", QuestionContext(mentions: [mail], quotes: ["x"], skill: skill))]
        for (name, along) in cases {
            check(ChatModel.outgoing("Passt das?", files: [], along: along, frontApp: "Mail", undone: [], online: true) == nil,
                  "online without Mac access, \(name) is never sent: it needs the review")
        }
        check(ChatModel.outgoing("Passt das?", files: [], along: QuestionContext(skill: skill), frontApp: nil, undone: [], online: true) == .typed("Passt das?"),
              "online without Mac access, a skill leaves only the typed words")
        guard case .local(let prompt)? = ChatModel.outgoing("Passt das?", files: ["/x/a.pdf"], along: cases[2].1, frontApp: nil, undone: [], online: false) else {
            return check(false, "on this Mac everything goes along")
        }
        check(prompt.hasPrefix("/skill:brief-verstehen Passt das?") && prompt.contains("SECRET-ID@example.test") && prompt.contains("\n> x") && prompt.contains("/x/a.pdf"),
              "on this Mac the skill comes first, then the words, the quote, the reference and the file")
        let destination = ShareDestination(PiModelSelection(providerID: "openai", modelID: "gpt-fixture", providerName: "OpenAI"), recipient: "account-a")
        let route = PiSession.LaunchRoute(key: "pi|openai|gpt-fixture").online(destination, .init(), rules: SourceSharing())
        let refused: Bool = { do { _ = try PiSession.message(.local(prompt), route: route); return false } catch { return error as? PiSession.Failure == .needsReview } }()
        check(refused, "should such a message meet an online AI after all, the last step before Pi refuses it")
        let asked = ChatMessage(role: .user, text: "Worum geht es?", along: QuestionContext(mentions: [mail])), answer = ChatMessage(role: .assistant, text: "Um Nebenkosten.", provenance: [])
        check(ChatModel.localHistorySources(in: [asked, answer][...]) == [.mail], "an answer after a mail picked with @ counts as resting on Mail, also when nothing was opened")
    }

    /// The whole way of a question with an online AI without Mac access, from the composer to what would be sent.
    private static func review(_ check: (Bool, String) -> Void, _ root: URL) async {
        SettingsModel.shared.showForSnapshot(online)
        defer { SettingsModel.shared.showForSnapshot(InferenceSettings()) }
        check(SettingsModel.shared.isRestrictedOnline, "the stand-in online AI has no Mac access")
        let chat = await chat(root, "review")
        var sent: [PiSession.Outgoing] = []
        chat.startForCheck = { _, _, outgoing in sent.append(outgoing) }
        chat.draft = "Passt das?"
        chat.along = QuestionContext(mentions: [mail], quotes: ["Am 31. Oktober."], skill: SkillUse(name: "brief-verstehen", title: "x"))
        chat.send()
        let pieces = chat.review?.plan.pieces ?? []
        check(sent.isEmpty && pieces.map(\.text) == ["Am 31. Oktober.", "Nebenkostenabrechnung 2025\nHausverwaltung Berger"],
              "Send opens the review with the quote and the mail's title as parts, and sends nothing")
        check(!pieces.contains { ($0.title + $0.text).contains("SECRET-ID") }, "the review never holds the reference itself")
        chat.dismissReview()
        check(chat.along.mentions == [mail] && chat.draft == "Passt das?" && sent.isEmpty, "Cancel keeps the words and the chips")
        chat.along.mentions = []
        chat.send()
        check(chat.review?.plan.pieces.map(\.text) == ["Am 31. Oktober."], "a chip taken away takes its part out of the review")
        chat.approveReview()
        var approved = ""
        if case .approved(let approval)? = sent.first { approved = approval.message }
        check(sent.count == 1 && approved.contains("Am 31. Oktober.") && !approved.contains("Nebenkosten") && !approved.contains("/skill"),
              "Share sends exactly the reviewed parts: \(sent.count)")
        sent = []
        chat.composer = ShareComposer(text: "Hallo", context: QuestionContext(skill: SkillUse(name: "brief-verstehen", title: "x")))
        chat.send()
        check(sent == [.typed("Hallo")] && chat.review == nil, "typed words alone go out as typed")

        // The lists: nothing is read for "@", and what needs the Mac is not offered.
        var asked = 0
        let menu = ComposerMenu(chat: chat, sources: MentionSources(host: { asked += 1; return .demo() }, files: { _ in [] }))
        chat.startForCheck = nil
        chat.replaceForSnapshot(sample, current: "k1", answering: false)
        menu.update("@", cursor: 1)
        try? await Task.sleep(for: .milliseconds(100))
        check(asked == 0 && menu.sections.rows.allSatisfy { $0.id.hasPrefix("file|") }, "\"@\" reads nothing from the Mac and offers files only")
        menu.update("/", cursor: 1)
        try? await Task.sleep(for: .milliseconds(100))
        let offered = Set(menu.sections.rows.map(\.id)), needsMac = PippaSkill.bundled.filter { $0.uses.contains(.mac) }.map { "skill|" + $0.name }
        check(offered.contains("skill|brief-verstehen") && offered.isDisjoint(with: needsMac) && !offered.contains("do|mail") && needsMac.count >= 2,
              "\"/\" leaves out what needs Mail, Calendar or Reminders: \(offered.count) offered")
        menu.close()
    }

    // MARK: Export, paste

    private static func export(_ check: (Bool, String) -> Void, _ root: URL) {
        let answer = "# Fällig\n\n| Was | Wann |\n|---|---|\n| Nachzahlung | 31. Oktober |\n\n```\n# kein Titel\n```"
        let conversation = Conversation(id: "e", title: "Neben/kosten: 2025?", updated: Date(), messages: [
            ChatMessage(role: .user, text: "Wann?", files: ["/x/Miete_2025.pdf"], along: QuestionContext(mentions: [mail], quotes: ["Zeile eins\nZeile zwei"])),
            ChatMessage(role: .assistant, text: answer)])
        let text = ConversationExport.markdown(conversation)
        check(text.contains("> Zeile eins\n> Zeile zwei") && text.contains("### Fällig") && text.contains("\n# kein Titel") && text.contains("Miete\\_2025.pdf") && text.contains("Nebenkostenabrechnung 2025")
              && !text.contains("SECRET-ID") && !text.contains("/x/"), "Markdown has the quote, the answer below its heading and names, no paths or ids")
        do {
            let folder = root.appendingPathComponent("export", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let files = try ConversationExport.write([conversation, conversation], as: .pdf, to: folder) + ConversationExport.write([conversation], as: .markdown, to: folder)
            let pdf = PDFDocument(url: files[0])?.string ?? ""
            check(Set(files.map(\.lastPathComponent)).count == 3 && files.allSatisfy { FileManager.default.fileExists(atPath: $0.path) }, "two of the same name stay two files: \(files.map(\.lastPathComponent))")
            check(pdf.contains("Nachzahlung") && pdf.contains("31. Oktober") && pdf.contains("Wann?"), "the PDF has the question and the table as text")
        } catch { check(false, "export: \(error)") }
    }

    private static func pasting(_ check: (Bool, String) -> Void) {
        let board = NSPasteboard(name: NSPasteboard.Name("pippa-keyboard-checks-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.clearContents(); board.setString("Hallo", forType: .string)
        check(PasteAction.content(board) == .text, "copied text is pasted as text")
        board.clearContents(); board.setData(Data([0x89, 0x50]), forType: .png)
        check(PasteAction.content(board) == .picture, "a copied picture becomes an attachment")
        board.clearContents(); board.setString("A1\tB1", forType: .string); board.setData(Data([1]), forType: .tiff)
        check(PasteAction.content(board) == .text, "cells from Excel stay text, though a picture of them comes along")
        board.clearContents(); board.writeObjects([URL(fileURLWithPath: "/tmp/a.pdf") as NSURL, URL(fileURLWithPath: "/tmp/b.pdf") as NSURL])
        check(PasteAction.content(board) == .files([URL(fileURLWithPath: "/tmp/a.pdf"), URL(fileURLWithPath: "/tmp/b.pdf")]), "files copied in the Finder become attachments")
        board.clearContents(); board.writeObjects([URL(string: "https://example.test/")! as NSURL])
        check(PasteAction.content(board) == .text, "a web address is no file")
    }

    // MARK: Speed

    /// The whole list ⌘K shows, per key, with 2,000 conversations of realistic length.
    private static func speed(_ check: (Bool, String) -> Void, _ root: URL) async {
        var state: UInt64 = 7
        func random(_ below: Int) -> Int { state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407; return Int((state >> 33) % UInt64(below)) }
        let parts = ["rech", "nung", "ver", "trag", "kün", "di", "gung", "miet", "zah", "lung", "über", "wei", "sung", "ter", "min", "ka", "len", "der", "fris", "ten", "brief", "amt"]
        let words = (0..<20_000).map { _ in (0..<(1 + random(4))).map { _ in parts[random(parts.count)] }.joined() }
        func text(_ count: Int) -> String { (0..<count).map { _ in words[min(random(words.count), random(words.count), random(words.count))] }.joined(separator: " ") }
        let all = (0..<2_000).map { number in
            Conversation(id: "s\(number)", title: text(4), updated: Date().addingTimeInterval(-Double(number) * 7_000), messages: (0..<14).map { turn in
                ChatMessage(role: turn % 2 == 0 ? .user : .assistant, text: text(turn % 2 == 0 ? 12 : 140), files: turn == 0 && number % 5 == 0 ? ["/x/Rechnung-\(number).pdf"] : [])
            })
        }
        let chat = await chat(root, "speed")
        chat.replaceForSnapshot(all, current: nil, answering: false)
        let palette = PaletteModel(chat: chat), clock = ContinuousClock()
        // While the index is built in the background the main thread stays free.
        var longest = 0.0
        let watch = Task { @MainActor in
            var last = clock.now
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(2)); let now = clock.now; longest = max(longest, milliseconds(last.duration(to: now))); last = now }
        }
        let index = await clock.measure { await ConversationIndex.shared.sync(chat.conversations) }
        watch.cancel()
        await watch.value
        var times: [Double] = []
        for typed in ["kündigung", "ueberweisung", "rechnug vertrag", "mietzahlungbrief", "xyzzyq"] {
            for length in 1...typed.count { times.append(milliseconds(await clock.measure { _ = await palette.results(for: String(typed.prefix(length))) })) }
        }
        times.sort()
        #if DEBUG
        let limit = 1_500.0, build = "debug, the limit of 50 ms counts in a release build"
        #else
        let limit = 50.0, build = "release"
        #endif
        let size = all.reduce(0) { $0 + $1.messages.reduce(0) { $0 + $1.text.utf8.count } } / 1_000_000
        check(times.last! < limit, String(format: "the whole ⌘K list with 2,000 conversations (%d MB): %.1f ms per key in the middle, %.1f ms at most; index in %.0f ms, main thread held %.0f ms at most (%@)",
                                          size, times[times.count / 2], times.last!, milliseconds(index), longest, build))
        await ConversationIndex.shared.sync([])
    }

    private static func milliseconds(_ duration: Duration) -> Double { Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15 }

    // MARK: Keys through the real window

    private static func window(_ check: (Bool, String) -> Void) async {
        let chat = ChatModel.shared, palette = PaletteModel.shared, menu = ComposerMenu.shared, sidebar = SidebarModel.shared
        SetupModel.shared.showForSnapshot(.ready(adoptedFrom: nil))
        menu.sources.showForSnapshot([.events: .ready([Mention(kind: .event, title: "Zahnarzt", detail: "Morgen", open: ["tool": "mcp__pippa__calendar_read"], key: "e1"),
                                                       Mention(kind: .event, title: "Elternabend", detail: "Do.", open: ["tool": "mcp__pippa__calendar_read"], key: "e2")]),
                                      .mail: .ready([mail])])
        var shown = sample
        shown[1].messages[0].files = ["/x/Rechnung.pdf"]
        chat.showSample(shown, current: "k1", answering: false)
        var sent: [String] = []
        chat.startForCheck = { _, text, _ in sent.append(text) }
        let stage = SidePanelChecks.Stage(keyboard: true)
        defer { stage.close(); chat.startForCheck = nil; palette.close(focus: false); menu.closeForSnapshot(); sidebar.selection = []; chat.showSample([], current: nil, answering: false) }
        var lastKeyTaken = false
        func key(_ characters: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) {
            lastKeyTaken = false
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: stage.window.windowNumber, context: nil, characters: characters,
                                                   charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code) else { continue }
                // As the app does it: a shortcut in the window comes before the field.
                if type == .keyDown, flags.contains(.command), stage.window.performKeyEquivalent(with: event) { lastKeyTaken = true; continue }
                stage.window.sendEvent(event)
            }
        }
        func type(_ text: String) { for letter in text { key(String(letter), 0) } }
        func arrow(_ code: Int, _ keyCode: UInt16, _ flags: NSEvent.ModifierFlags = []) { key(String(UnicodeScalar(code)!), keyCode, flags.union([.function, .numericPad])) }
        func up(_ flags: NSEvent.ModifierFlags = []) { arrow(NSUpArrowFunctionKey, 126, flags) }
        func down(_ flags: NSEvent.ModifierFlags = []) { arrow(NSDownArrowFunctionKey, 125, flags) }
        func enter(_ flags: NSEvent.ModifierFlags = []) { key("\r", 36, flags) }
        func escape() { key("\u{1B}", 53) }

        let typing = { stage.window.firstResponder is NSTextView }
        /// ⌘K is open and its field, not the question's further down, has the keyboard.
        func searching() -> Bool {
            guard palette.isOpen, let view = stage.window.firstResponder as? NSTextView else { return false }
            return view.convert(view.bounds, to: nil).midY > stage.window.frame.height / 2
        }
        func openPalette() async {
            palette.open()
            if !(await stage.holds(searching)) { check(false, "⌘K has the keyboard: \(palette.isOpen) \(typing())") }
        }
        check(await stage.holds(typing), "the question field has the keyboard at first")
        up()
        check(await stage.holds { chat.draft == "Wann ist die Nachzahlung fällig?" }, "↑ in the empty field brings back the last question: \(chat.draft)")
        chat.composer = ShareComposer()
        _ = await stage.holds { chat.composer.isEmpty }

        // "@" and "/".
        type("Wann ist @zahn")
        check(await stage.holds { menu.sections.rows.map(\.title) == ["Zahnarzt"] }, "\"@zahn\" finds the event: \(menu.sections.rows.map(\.title))")
        escape()
        check(await stage.holds { !menu.isOpen && chat.draft == "Wann ist @zahn" }, "Escape closes the list and keeps the words")
        chat.composer = ShareComposer()
        _ = await stage.holds { chat.composer.isEmpty }
        type("@")
        check(await stage.holds { menu.isOpen && menu.chosen == "mail|" + mail.id.dropFirst(5) || menu.sections.rows.count >= 3 }, "\"@\" alone offers what there is")
        let rows = menu.sections.rows
        down()
        check(await stage.holds { menu.chosen == rows.dropFirst().first?.id }, "the arrows move in the list, not in the text")
        enter()
        check(await stage.holds { !menu.isOpen && chat.draft.isEmpty && chat.along.mentions.count == 1 && !chat.isAnswering }, "Return puts it into the question as a chip and sends nothing: \(chat.along.mentions.map(\.title))")
        check(await stage.holds(typing), "and the person goes on typing")
        chat.composer = ShareComposer()
        _ = await stage.holds { chat.composer.isEmpty }
        // Every key AppKit turns into "send", with the list open and before it is there.
        let returns: [(name: String, press: () -> Void)] = [("Return", { enter() }), ("⇧Return", { enter(.shift) }), ("Enter on the keypad", { key("\u{3}", 76, .numericPad) }), ("⌘Return", { enter(.command) })]
        func empty() async { sent = []; menu.close(); chat.composer = ShareComposer(); _ = await stage.holds { chat.composer.isEmpty && !menu.isOpen } }
        for (name, press) in returns {
            await empty()
            type("Wann ist @zahn")
            let opened = await stage.holds { menu.isOpen && menu.chosen != nil }
            press()
            check(await stage.holds { sent.isEmpty && !menu.isOpen && chat.along.mentions.count == 1 && chat.draft == "Wann ist zahn" } && opened, "\(name) in the open list chooses, and sends nothing: \(sent) “\(chat.draft)”")
            await empty()
            type("Wann ist @zahn")
            // ⌘Return belongs to a button, which comes on with the first letter: as soon as it takes the key.
            for _ in 0..<(name == "⌘Return" ? 120 : 1) {
                press()
                if name != "⌘Return" || lastKeyTaken { break }
                try? await Task.sleep(for: .milliseconds(8))
            }
            check(await stage.holds { sent.isEmpty && chat.along.mentions.count == 1 && chat.draft == "Wann ist zahn" }, "\(name) before the list is there waits for it: \(sent) “\(chat.draft)”")
        }
        await empty()
        // Nothing matches, and sources macOS has not allowed: Return belongs to the question.
        menu.sources.showForSnapshot([.people: .locked(denied: false), .events: .locked(denied: true)])
        for (name, press) in returns {
            for question in ["Wir sind @home", "Wann denn?"] {
                await empty()
                type(question)
                let quiet = await stage.holds { !menu.isOpen && chat.draft == question }
                check(quiet, "“\(question)” is no reason for a list: \(menu.chosen ?? "-")")
                if quiet { press() }
                check(await stage.holds { sent == [question] && chat.composer.isEmpty }, "and \(name) sends the question: \(sent)")
            }
        }
        // The quiet line and the choice behind it: both are open lists, so Return is theirs, chosen row or not.
        for unfinished in ["Wir treffen uns @", "@"] {
            sent = []
            chat.composer = ShareComposer()
            _ = await stage.holds { chat.composer.isEmpty && !menu.isOpen }
            type(unfinished)
            _ = await stage.holds { menu.isOpen && menu.sections.rows.last?.id == "allow" }
            for _ in 0..<menu.sections.rows.count where menu.chosen != "allow" { down() }
            enter()
            let choice = await stage.holds { menu.isOpen && menu.sections.rows.count == 2 && menu.sections.rows.allSatisfy(\.locked) && menu.chosen == nil }
            enter(); enter(.command); enter()
            check(await stage.holds { sent.isEmpty && menu.isOpen && chat.draft == unfinished } && choice,
                  "“\(unfinished)”, ↓ to what is not allowed yet, Return, Return: the choice stays open and nothing is sent: \(choice) \(sent)")
            escape()
        }
        sent = []
        // Return right after the last letter, before the list is there.
        sent = []
        chat.composer = ShareComposer()
        menu.sources.showForSnapshot([.events: .ready([Mention(kind: .event, title: "Zahnarzt", detail: "Morgen", open: ["tool": "mcp__pippa__calendar_read"], key: "e1")]), .people: .locked(denied: false)])
        _ = await stage.holds { chat.composer.isEmpty && !menu.isOpen }
        type("@"); _ = await stage.holds { menu.isOpen }
        type("zahn"); enter()
        check(await stage.holds { !menu.isOpen && chat.along.mentions.map(\.title) == ["Zahnarzt"] && sent.isEmpty }, "Return waits for the list of what was just typed: \(chat.along.mentions.map(\.title)) \(sent)")
        chat.composer = ShareComposer()
        _ = await stage.holds { chat.composer.isEmpty && !menu.isOpen }
        type("@"); _ = await stage.holds { menu.isOpen }
        type("home"); enter()
        check(await stage.holds { sent == ["@home"] && chat.composer.isEmpty && !menu.isOpen }, "and sends the question when nothing matches: \(sent)")
        sent = []
        chat.composer = ShareComposer()
        menu.dismiss()
        menu.sources.showForSnapshot([.mail: .ready([mail])])
        _ = await stage.holds { chat.composer.isEmpty && !menu.isOpen }
        type("?")
        check(await stage.holds { chat.draft == "?" }, "in the same field: \(chat.draft)")
        chat.composer = ShareComposer()
        _ = await stage.holds { chat.composer.isEmpty }
        type("/")
        check(await stage.holds { menu.sections.count == 1 && menu.sections.rows.count >= 10 && menu.sections.rows.allSatisfy { $0.id.hasPrefix("skill|") } },
              "\"/\" lists her skills and nothing else: \(menu.sections.map(\.title)) \(menu.sections.rows.count)")
        // The start page learns questions that come back. Pippa's own words and what leans on a chip are none.
        let told = (chat.onSend, chat.onOwnWords)
        var habits: [String] = [], own: [String] = []
        (chat.onSend, chat.onOwnWords) = ({ text, along, _, _ in if !along { habits.append(text) } }, { own.append($0) })
        enter()
        check(await stage.holds { chat.along.skill != nil && !chat.draft.isEmpty && !chat.draft.hasPrefix("/") }, "Return takes the skill with its question: \(chat.draft)")
        check(own == [chat.draft], "whose words are Pippa's, not the person's: \(own)")
        for (name, context) in [("a skill", QuestionContext(skill: chat.along.skill)), ("something picked with @", QuestionContext(mentions: [mail])), ("a quote", QuestionContext(quotes: ["x"])), ("nothing", QuestionContext())] {
            chat.showSample(shown, current: "k1", answering: false)
            habits = []
            chat.submit(ShareComposer(text: "Was heißt das?", context: context))
            check(habits.isEmpty == !context.isEmpty, "a question with \(name) beside it is \(context.isEmpty ? "one" : "no") habit to learn from")
        }
        (chat.onSend, chat.onOwnWords) = told
        sent = []
        chat.showSample(shown, current: "k1", answering: false)
        chat.composer = ShareComposer()

        // ⌘K.
        palette.open()
        check(await stage.holds { palette.isOpen && palette.chosen != nil && stage.window.firstResponder is NSTextView }, "⌘K opens with the first result chosen")
        type("ueberweisnug")
        check(await stage.holds { palette.chosen == "conversation|k3" }, "typing finds a conversation by its text, through a typo and with ue for ü: \(palette.query) \(palette.chosen ?? "-")")
        escape()
        check(await stage.holds { !palette.isOpen && typing() }, "Escape closes it and the question field has the keyboard again: \(String(describing: stage.window.firstResponder).prefix(60))")
        type("a")
        check(await stage.holds { chat.draft == "a" }, "what is typed then goes into the question")
        chat.draft = ""
        palette.open()
        _ = await stage.holds { palette.isOpen }
        let first = palette.chosen
        down(); down(); up()
        check(await stage.holds { palette.chosen == palette.sections.rows[1].id && palette.chosen != first }, "the arrows move the choice")
        let second = palette.chosen
        key("\u{3}", 76, .numericPad)
        check(await stage.holds { !palette.isOpen && chat.currentID.map { "conversation|" + $0 } == second }, "Enter on the keypad opens the chosen conversation, like Return: \(chat.currentID ?? "-")")
        // While an input method composes a letter, Return and the arrows are its own.
        await openPalette()
        let field = stage.window.firstResponder as? NSTextView
        func compose() { field?.setMarkedText("e", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0)) }
        /// Open, with the first row of whatever is listed: no key has moved the choice or run it.
        func untouched() -> Bool { palette.isOpen && palette.sections.rows.count > 1 && palette.chosen == palette.sections.rows.first?.id }
        compose()
        let composing = field?.hasMarkedText() == true
        down()
        let stayed = await stage.holds(untouched)
        compose()
        enter()
        check(await stage.holds(untouched) && composing && stayed, "while a letter is being composed, ↓ and Return choose nothing in ⌘K: \(composing) \(stayed) \(palette.isOpen)")
        field?.unmarkText()
        palette.close()
        _ = await stage.holds { !palette.isOpen }
        // A half-written question waits while something else is looked for.
        chat.showSample(shown, current: "k1", answering: false)
        sent = []
        chat.draft = "Halb geschr"
        await openPalette()
        palette.chosen = "file|/x/Rechnung.pdf"
        _ = await stage.holds { palette.chosen == "file|/x/Rechnung.pdf" }
        enter(.command)
        check(await stage.holds { !palette.isOpen && chat.attachments.map(\.path) == ["/x/Rechnung.pdf"] && chat.draft == "Halb geschr" && sent.isEmpty },
              "⌘↩ in ⌘K puts the file to the half-written question and sends nothing: \(chat.attachments.map(\.lastPathComponent)) \(sent)")
        enter(.command)
        check(await stage.holds { sent == ["Halb geschr"] }, "with ⌘K closed ⌘↩ sends again: \(sent)")
        chat.showSample(shown, current: "k1", answering: false)
        chat.composer = ShareComposer()
        // A question from Pippa waits under ⌘K: Escape closes ⌘K, and is no answer. Never the alert, also between two conversations.
        Approvals.shared.present("chat") {}
        defer { Approvals.shared.dismiss("chat") }
        chat.showSample(shown, current: "k1", answering: true)
        let question = Task { await Approvals.shared.ask(PiUIRequest(id: "under-palette", method: "confirm", title: "Send this mail?", message: "To: anna@example.test", options: ["Don’t Send", "Send"])) }
        _ = await stage.holds { Approvals.shared.questions.count == 1 }
        await openPalette()
        if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: stage.window.windowNumber,
                                        context: nil, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53) {
            _ = stage.window.performKeyEquivalent(with: event)
        }
        check(await stage.holds { Approvals.shared.questions.count == 1 }, "Escape in ⌘K is no answer to a question under it")
        if palette.isOpen { escape() }
        check(await stage.holds { !palette.isOpen && Approvals.shared.questions.count == 1 }, "it closes ⌘K, and the question still waits: \(palette.isOpen) \(Approvals.shared.questions.count)")
        Approvals.shared.answer("under-palette", .cancelled)
        _ = await question.value
        chat.showSample(shown, current: "k1", answering: false)
        chat.composer = ShareComposer()
        await openPalette()
        type("xyzzyq")
        check(await stage.holds { palette.nothingFound }, "nothing found is said as such")
        escape()
        _ = await stage.holds { !palette.isOpen }

        await cards(check, stage, chat, type: type, enter: { enter() }, escape: escape)
        chat.showSample(shown, current: "k1", answering: false)
        _ = await stage.holds { !chat.isAnswering && chat.composer.isEmpty }

        // The list of conversations.
        chat.showSample(sample, current: "k1", answering: false)
        guard let table = stage.views(NSTableView.self).first else { return check(false, "the list is there") }
        stage.window.makeFirstResponder(table)
        _ = await stage.holds { chat.currentID == "k1" }
        check(table.selectionHighlightStyle == .none, "the system's own bar does not lie under the rows")
        down()
        check(await stage.holds { chat.currentID == "k2" }, "↓ opens the next conversation: \(chat.currentID ?? "-")")
        check(stage.window.firstResponder === table, "and the list keeps the keyboard")
        down(.shift)
        check(await stage.holds { sidebar.selection == ["k2", "k3"] }, "⇧↓ adds the next: \(sidebar.selection.sorted())")
        down(.shift)
        check(await stage.holds { sidebar.selection == ["k2", "k3", "k4"] }, "⇧↓ chooses several: \(sidebar.selection.sorted())")
        key("\u{7F}", 51)
        check(await stage.holds { chat.conversations.map(\.id) == ["k1"] && sidebar.selection.isEmpty }, "⌫ deletes them: \(chat.conversations.map(\.id))")
        chat.undoDeletion()
        check(await stage.holds { chat.conversations.map(\.id) == ["k1", "k2", "k3", "k4"] && chat.currentID == "k2" }, "Undo brings them back, and the open one opens again: \(chat.currentID ?? "-")")
        // ⌘Z in the window: one step for each deletion. An event ends what was typed before.
        if let event = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) { NSApp.postEvent(event, atStart: false) }
        _ = await stage.holds { stage.window.undoManager?.groupingLevel == 0 }
        let ownUndo = chat.undoManager, undo = stage.window.undoManager
        chat.undoManager = { undo }
        defer { chat.undoManager = ownUndo }
        func shows(_ ids: [String]) async -> Bool { await stage.holds { chat.conversations.map(\.id) == ids } }
        chat.delete("k3"); chat.delete("k4")
        _ = await shows(["k1", "k2"])
        undo?.undo()
        check(await shows(["k1", "k2", "k4"]), "⌘Z in the window brings back the last deletion alone: \(chat.conversations.map(\.id))")
        undo?.undo()
        check(await shows(["k1", "k2", "k3", "k4"]), "the second ⌘Z the one before: \(chat.conversations.map(\.id))")
        sidebar.search = "sonnencreme"
        check(await stage.holds { table.numberOfRows < 5 }, "search leaves what matches: \(table.numberOfRows) rows")
        sidebar.search = ""
    }
}
