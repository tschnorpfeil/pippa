import AppKit
import PDFKit
import PippaCore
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
        await deleting(check, root)
        export(check, root)
        pasting(check)
        facts(check, root)
        await speed(check, root)
        await window(check)
        return failures == 0 ? 0 : 1
    }

    private static var sample: [Conversation] {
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

    private static let mail = Mention(kind: .mail, title: "Nebenkostenabrechnung 2025", detail: "Hausverwaltung Berger",
                                      open: ["tool": "mcp__pippa__mail_read", "message_id": "SECRET-ID@example.test"])
    /// An online AI without Mac access; its address leads nowhere, and there is no key for it.
    private static let online = InferenceSettings(policy: .customAlways, connection: ModelConnection(
        provider: .compatible, endpoint: URL(string: "https://llm.example.invalid/v1"), modelID: "m-fixture"))

    /// A chat of its own in a folder of its own. Nothing it sends reaches Pi.
    private static func chat(_ root: URL, _ name: String, trash: @escaping @Sendable (URL) throws -> Void = { _ in }) async -> ChatModel {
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

    // MARK: "@"

    /// Every reference opened with the tool and arguments it names, by the same server Pi talks to.
    private static func references(_ check: (Bool, String) -> Void) async {
        let now = Date(), demo = DemoIntegrations(granted: true)
        demo.calendarEvents = (1...3).map { CalendarEvent(id: "event-\($0)", title: "Zahnarzt", start: now.addingTimeInterval(Double($0) * 90_000), end: now.addingTimeInterval(Double($0) * 90_000 + 1800), allDay: false, calendar: "Privat") }
        let mails = (1...3).map { MailMessage(subject: "Elternabend", sender: "Schule <\($0)@example.test>", date: now, body: "Text \($0)", attachmentNames: [], messageID: "mail-\($0)@example.test") }
        demo.inboxMails = mails
        var host = PippaMCPHost(integrations: demo, sheets: DemoSheetReader(granted: true),
                                hostData: DemoHostData(integrations: demo, mails: mails.map { MailHeader(subject: $0.subject, sender: $0.sender, date: now, mailbox: "Eingang", preview: "", messageID: $0.messageID) }, reminders: [ReminderItem(id: "reminder-1", title: "Miete", list: "Privat"), ReminderItem(id: "reminder-2", title: "Miete", list: "Arbeit")], now: now))
        host.front = DemoFrontApp(); host.contacts = DemoContactsStore()
        let sources = MentionSources(host: { host }, files: { _ in [] })
        sources.load()
        for _ in 0..<200 where sources.states.values.contains(where: { if case .loading = $0 { true } else { false } }) { try? await Task.sleep(for: .milliseconds(10)) }
        var all: [Mention] = await sources.people("berger")
        for state in sources.states.values { if case .ready(let mentions) = state { all += mentions } }
        check(Set(all.map(\.kind)) == Set(Mention.Kind.allCases), "\"@\" has people, events, reminders, mails and tabs: \(all.count)")
        check(Set(all.map(\.id)).count == all.count, "two with the same title stay two")
        let tools = PippaMCPTools(host: host)
        for kind in Mention.Kind.allCases {
            var missed: [String] = []
            for mention in all where mention.kind == kind {
                // As the model reads it: from the line in the prompt.
                let line = (QuestionContext.prompt(mentions: [mention]) ?? "").split(separator: "\n").last ?? ""
                guard let data = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any], var open = data["open"] as? [String: Any],
                      let tool = open.removeValue(forKey: "tool") as? String else { missed.append(mention.title); continue }
                let request: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": tool.replacingOccurrences(of: "mcp__pippa__", with: ""), "arguments": open]]
                let reply = await tools.handle((try? JSONSerialization.data(withJSONObject: request)) ?? Data()).map { String(decoding: $0, as: UTF8.self) } ?? ""
                let wanted = (data["id"] ?? data["url"] ?? open["message_id"] ?? open["query"]) as? String ?? "-"
                let plain = reply.replacingOccurrences(of: "\\", with: "")
                if !plain.contains(wanted) || plain.contains("\"isError\":true") { missed.append(mention.title + " " + String(plain.prefix(300))) }
            }
            check(missed.isEmpty, "Pippa's own reader opens exactly the \(kind.rawValue) picked\(missed.first.map { ": " + $0 } ?? "")")
        }
    }

    /// The stand-ins grant access the moment they are asked: what is still "not determined" was never asked.
    private static func asksNothing(_ check: (Bool, String) -> Void, _ root: URL) async {
        let demo = DemoIntegrations(granted: false), front = DemoFrontApp(access: .notDetermined), contacts = DemoContactsStore(access: .notDetermined)
        var host = PippaMCPHost(integrations: demo, sheets: DemoSheetReader(granted: false), hostData: DemoHostData(integrations: demo))
        host.front = front; host.contacts = contacts
        let chat = await chat(root, "asks"), sources = MentionSources(host: { host }, files: { _ in [] })
        chat.replaceForSnapshot(sample, current: "k1", answering: false)
        let menu = ComposerMenu(chat: chat, sources: sources)
        func untouched() async -> [MentionSources.Source] {
            var left: [MentionSources.Source] = []
            if await contacts.access(ask: false) == .notDetermined { left.append(.people) }
            for (source, integration) in [(MentionSources.Source.events, Integration.calendar), (.reminders, .reminders), (.mail, .mail)] where await demo.access(integration) == .notDetermined { left.append(source) }
            if await front.frontAccess(FrontApp(name: "Safari", bundleID: FrontApp.safari, pid: 0), ask: false) == .notDetermined { left.append(.tabs) }
            return left
        }
        func locked() -> [String] { menu.sections.rows.filter(\.locked).map(\.id) }
        func waits(_ until: () -> Bool) async -> Bool {
            for _ in 0..<200 { if until() { return true }; try? await Task.sleep(for: .milliseconds(10)) }
            return false
        }
        for text in ["@", "@a", "@an", "@ann"] { menu.update(text, cursor: text.count); try? await Task.sleep(for: .milliseconds(30)) }
        menu.close()
        menu.update("@", cursor: 1)
        check(await waits { locked().count == 5 }, "\"@\" says for each of the five what is not allowed yet: \(locked().count)")
        check(await untouched() == MentionSources.Source.allCases, "and by itself never makes macOS ask")
        menu.step(1); menu.step(1); menu.step(-1)
        check(await untouched() == MentionSources.Source.allCases, "moving through the list asks nothing either")
        if let row = menu.sections.rows.first(where: { $0.id == "allow|events" }) { menu.run(row) }
        check(await waits { locked().count == 4 }, "choosing Calendar opens it")
        check(await untouched() == [.people, .reminders, .mail, .tabs], "and only that one was asked for")
        menu.close()
    }

    // MARK: Deleting and Undo

    private static func deleting(_ check: (Bool, String) -> Void, _ root: URL) async {
        let place = root.appendingPathComponent("deleting", isDirectory: true), folder = place.appendingPathComponent("conversations"), sessions = place.appendingPathComponent("pi-sessions")
        let bin = root.appendingPathComponent("trash", isDirectory: true), fm = FileManager.default
        for url in [folder, sessions, bin] { try? fm.createDirectory(at: url, withIntermediateDirectories: true) }
        for conversation in sample { try? JSONEncoder().encode(conversation).write(to: folder.appendingPathComponent("\(conversation.id).json")) }
        // Pi's own session and the one an online AI had, for each.
        for id in sample.map(\.id) { for name in [id, id + "_online-abc"] {
            try? Data("{\"type\":\"session\",\"id\":\"\(name)\",\"cwd\":\"/tmp\"}\n{\"text\":\"kept \(name)\"}\n".utf8).write(to: sessions.appendingPathComponent("2026_\(name).jsonl"))
        } }
        func files() -> [String: Data] {
            var found: [String: Data] = [:]
            for directory in [folder, sessions] { for name in (try? fm.contentsOfDirectory(atPath: directory.path)) ?? [] { found[name] = try? Data(contentsOf: directory.appendingPathComponent(name)) } }
            return found
        }
        func settled(_ until: () -> Bool) async -> Bool {
            for _ in 0..<200 { if until() { return true }; try? await Task.sleep(for: .milliseconds(10)) }
            return false
        }
        let before = files()
        let chat = await chat(root, "deleting", trash: { url in try FileManager.default.moveItem(at: url, to: bin.appendingPathComponent(url.lastPathComponent)) })
        check(chat.conversations.map(\.id) == ["k1", "k2", "k3", "k4"] && before.count == 12, "four conversations with their Pi sessions")
        chat.select("k2"); chat.draft = "Noch eine Frage"; chat.along.quotes = ["Am Donnerstag"]
        chat.undoneNotes["k1"] = ["Termin"]
        let shown = chat.conversations
        chat.delete(["k1", "k2"])
        check(chat.conversations.map(\.id) == ["k3", "k4"] && chat.currentID == nil && chat.composer.isEmpty, "both are gone from the list, and the question field is empty")
        check(await settled { files().count == 6 }, "and from both folders: \(files().count)")
        check((try? fm.contentsOfDirectory(atPath: bin.path))?.isEmpty == true, "nothing is in the Trash while Undo works")
        chat.undoDeletion()
        await chat.restoring?.value
        check(files() == before, "Undo brings every file back as it was, Pi's sessions too")
        check(chat.conversations == shown && chat.currentID == "k2" && chat.draft == "Noch eine Frage" && chat.along.quotes == ["Am Donnerstag"] && chat.undoneNotes["k1"] == ["Termin"],
              "and the list, the open conversation, its draft with the quote and the notes for Pi")
        check((try? fm.contentsOfDirectory(atPath: place.appendingPathComponent("deleted-conversations").path))?.isEmpty != false, "nothing is left behind where they waited")
        chat.delete("k1"); chat.delete("k3")
        let first = chat.deletions.first?.id
        chat.undoDeletion(first)
        await chat.restoring?.value
        check(chat.conversations.map(\.id) == ["k1", "k2", "k4"] && chat.deletions.count == 1, "Undo of an earlier deletion leaves the later one")
        _ = await settled { files().count == 9 }
        // Pippa quit before Undo had passed: the next launch puts the rest into the Trash.
        let next = ConversationStore(folder: folder, sessions: sessions, trash: { url in try FileManager.default.moveItem(at: url, to: bin.appendingPathComponent(url.lastPathComponent)) })
        _ = next.load()
        check((try? fm.contentsOfDirectory(atPath: bin.path))?.isEmpty == true, "another process reading the conversations ends no Undo")
        next.discardEarlier(); next.flush()
        check(Set((try? fm.contentsOfDirectory(atPath: bin.path)) ?? []) == ["k3.json", "2026_k3.jsonl", "2026_k3_online-abc.jsonl"], "at the next launch it goes to the Trash, whole")
        chat.replaceForSnapshot(sample, current: "k1", answering: true)
        check(!chat.canDelete("k1") && chat.canDelete("k2"), "the conversation being answered cannot be deleted")
        chat.delete(["k1", "k2"])
        check(chat.conversations.contains { $0.id == "k1" } && !chat.conversations.contains { $0.id == "k2" }, "deleting several leaves it in the list")
    }

    // MARK: Export, paste, facts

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

    private static func facts(_ check: (Bool, String) -> Void, _ root: URL) {
        let chat = ChatModel(store: ConversationStore(folder: root.appendingPathComponent("facts/conversations"), sessions: root.appendingPathComponent("facts/pi-sessions")))
        chat.replaceForSnapshot(sample, current: "k1", answering: true)
        chat.apply(.notice(#"{"v":1,"facts":["0479aa0fd6711f40"]}"#, kind: "pippa-memory"), in: "k1")
        check(chat.current?.messages.last?.facts == [PersonalMemoryStore.digest("Wohnt in Köln")], "which saved facts went along is kept with the answer, by name only")
        chat.leaveOut("Wohnt in Köln", true, in: "k1")
        let out = chat.current?.withoutFacts
        chat.leaveOut("Wohnt in Köln", false, in: "k1")
        check(out == ["0479aa0fd6711f40"] && chat.current?.withoutFacts == nil && chat.conversations[1].withoutFacts == nil, "a fact is left out of this conversation only, and comes back")
        chat.replaceForSnapshot(sample, current: "k1", answering: false)
        chat.open("k3", at: 1, words: "überweisung")
        check(chat.currentID == "k3" && chat.passage?.message == chat.current?.messages[1].id && (chat.passage?.position ?? 0) > 0.3, "a found place opens its conversation at the message and where in it")
        let long = String(repeating: "a", count: QuestionContext.maxQuote + 50)
        chat.quote("  Erste Stelle \n"); chat.quote("Erste Stelle"); chat.quote("  \n"); chat.quote(long)
        check(chat.along.quotes.first == "Erste Stelle" && chat.along.quotes.count == 2 && chat.along.quotes[1].count == QuestionContext.maxQuote + 1, "a quote goes along once, trimmed and cut")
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
        chat.showSample(sample, current: "k1", answering: false)
        let stage = SidePanelChecks.Stage(keyboard: true)
        defer { stage.close(); palette.close(focus: false); menu.closeForSnapshot(); sidebar.selection = []; chat.showSample([], current: nil, answering: false) }
        func key(_ characters: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: stage.window.windowNumber, context: nil, characters: characters,
                                                   charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code) else { continue }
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
        type("?")
        check(await stage.holds { chat.draft == "?" }, "in the same field: \(chat.draft)")
        chat.composer = ShareComposer()
        _ = await stage.holds { chat.composer.isEmpty }
        type("/")
        check(await stage.holds { menu.sections.rows.count >= 10 }, "\"/\" lists what Pippa can do: \(menu.sections.rows.count)")
        enter()
        check(await stage.holds { chat.along.skill != nil && !chat.draft.isEmpty && !chat.draft.hasPrefix("/") }, "Return takes the skill with its question: \(chat.draft)")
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
        enter()
        check(await stage.holds { !palette.isOpen && chat.currentID.map { "conversation|" + $0 } == second }, "Return opens the chosen conversation: \(chat.currentID ?? "-")")
        palette.open()
        _ = await stage.holds { palette.isOpen && typing() }
        type("xyzzyq")
        check(await stage.holds { palette.nothingFound }, "nothing found is said as such")
        escape()
        _ = await stage.holds { !palette.isOpen }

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
        sidebar.search = "sonnencreme"
        check(await stage.holds { table.numberOfRows < 5 }, "search leaves what matches: \(table.numberOfRows) rows")
        sidebar.search = ""
    }
}
