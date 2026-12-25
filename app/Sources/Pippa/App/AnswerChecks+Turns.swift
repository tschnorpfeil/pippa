import AppKit
import PiRPC
import PippaCore
import SwiftUI

/// What must not get lost or lead astray around an answer: an edited question that ends badly, a quit in the middle of it,
/// Pippa Island while she writes, reading aloud, and what was offered before another AI was chosen.
extension AnswerChecks {
    static func turns(_ check: (Bool, String) -> Void) async {
        await typing(check)
        await quitting(check)
        await following(check)
        await stoppedAtOnce(check)
        await fromFurtherUp(check)
        await inTheIsland(check)
        await stillThere(check)
        await otherAI(check)
        await alreadyThere(check)
        await headingStays(check)
        await replacing(check)
    }

    /// A table longer than the window, in an answer: its heading stays at the top while its rows go by.
    private static func headingStays(_ check: (Bool, String) -> Void) async {
        let rows = (1...20).map { "| Posten \($0) | \($0 * 7),00 € |" }.joined(separator: "\n"), more = Array(repeating: "Danach steht noch etwas Text.", count: 30).joined(separator: "\n\n")
        // What scrolls under a bar with the system's fading can't be drawn into an image, so without it here.
        Theme.drawsGlass = false
        defer { Theme.drawsGlass = true }
        let stage = Stage([asked("Welche Posten?", 60), answered("Hier sind alle Posten der Abrechnung:\n\n| Bezeichnung | Betrag |\n|---|---:|\n" + rows + "\n\n" + more)], answering: false, height: 460)
        defer { stage.close() }
        await stage.wait(1.4)
        /// A strip of the window, `height` high, `down` below the upper edge of what can be read.
        func strip(_ down: CGFloat, _ height: CGFloat) -> Data? {
            guard let scroll = stage.scroll, let root = stage.window.contentView else { return nil }
            let area = root.convert(NSRect(x: scroll.bounds.midX - 340, y: 0, width: 400, height: scroll.bounds.height), from: scroll)
            let top = root.isFlipped ? area.minY + scroll.contentInsets.top + down : area.maxY - scroll.contentInsets.top - down - height
            let part = NSRect(x: area.minX, y: top, width: area.width, height: height)
            guard let rep = root.bitmapImageRepForCachingDisplay(in: part) else { return nil }
            root.cacheDisplay(in: part, to: rep)
            if let folder = ProcessInfo.processInfo.environment["PIPPA_CHECK_PICTURES"] { try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("strip-\(Int(stage.top))-\(Int(down)).png")) }
            return rep.tiffRepresentation
        }
        guard let table = stage.views(AnswerBlockHost.self).max(by: { $0.frame.height < $1.frame.height }), let clip = stage.scroll?.contentView else { return check(false, "the table is there") }
        /// How much of the table is above what can be read. On a busy Mac the page may still be on its way to its end.
        func above() -> CGFloat { clip.bounds.minY + (stage.scroll?.contentInsets.top ?? 0) - table.convert(table.bounds, to: clip).minY }
        for _ in 0..<15 where abs(above() - 120) > 1 { stage.scrollUp(above() - 120); await stage.wait(0.4) }
        let place = stage.top, heading = strip(24, 16), below = strip(120, 60)
        stage.scrollUp(41)
        await stage.wait(0.4)
        check(table.frame.height > 400 && stage.top < place && heading != nil && strip(24, 16) == heading && strip(120, 60) != below, "a long table keeps its heading in view inside an answer (\(Int(place)) → \(Int(stage.top)) down)")
    }

    static func asked(_ text: String, _ ago: Double) -> ChatMessage {
        var message = ChatMessage(role: .user, text: text); message.asked = Date().addingTimeInterval(-ago); return message
    }
    static func answered(_ text: String) -> ChatMessage {
        var message = ChatMessage(role: .assistant, text: text); message.duration = 3; return message
    }
    static func shape(_ messages: [ChatMessage]?) -> [String] { (messages ?? []).map { $0.text + ($0.error == nil ? "" : "!") } }

    /// A draft corrected letter by letter: written every half second, also when the typing never pauses, and before anything ends.
    private static func typing(_ check: (Bool, String) -> Void) async {
        let home = Home(Pippa.supportDirectory.deletingLastPathComponent().appendingPathComponent("typing", isDirectory: true)), chat = await home.chat()
        let answer = answered("Hier:\n\n```draft\nErster Text\n```"), file = home.conversations.appendingPathComponent("edit.json")
        chat.conversations = [Conversation(id: "edit", title: "Brief", updated: Date(), messages: [asked("Brief?", 60), answer]), Conversation(id: "other", title: "Other", updated: Date(), messages: [asked("x", 9)])]
        chat.currentID = "edit"
        chat.save("edit"); chat.store.flush()
        var written = 0, last = home.text(file)
        func look() { chat.store.flush(); let now = home.text(file); if now != last { written += 1; last = now } }
        func type(_ text: String) { chat.edit(DraftEdit(block: 1, source: "Erster Text", to: "", subject: "", body: text), in: answer.id) }
        func isThere(_ text: String) -> Bool { chat.store.flush(); return home.saved("edit").last?.contains(text) == true }
        let words = "Ein neuer Text, Wort für Wort"
        let begin = ContinuousClock.now
        for end in 1...words.count { type(String(words.prefix(end))); look(); try? await Task.sleep(for: .milliseconds(50)) }
        let meanwhile = written, halves = Int((ContinuousClock.now - begin) / .milliseconds(500))
        for _ in 0..<150 where !isThere(words) { try? await Task.sleep(for: .milliseconds(20)) }
        look()
        check((1...halves + 1).contains(meanwhile) && written <= meanwhile + 1 && isThere(words), "a draft is saved every half second, not with every letter, also when the typing never pauses (\(meanwhile) times while typing, \(written) in all, \(home.saved("edit").last ?? "-"))")
        let ends: [(String, () -> Void)] = [
            ("another conversation", { chat.select("other") }), ("a new conversation", { chat.newConversation() }),
            ("quitting", { NotificationCenter.default.post(name: NSApplication.willTerminateNotification, object: nil) }),
        ]
        for (index, (name, act)) in ends.enumerated() {
            chat.select("edit")
            let text = "Fassung \(index)"
            type(text)
            act()
            if name != "quitting" { for _ in 0..<150 where !isThere(text) { try? await Task.sleep(for: .milliseconds(20)) } }
            check(isThere(text), "\(name) saves what was typed a moment ago")
        }
        chat.select("edit")
        type("Vor dem Löschen")
        chat.delete("edit")
        let again = await home.copy().launch()
        again.undoDeletion()
        check(again.conversations.contains { $0.id == "edit" && $0.messages.last?.text.contains("Vor dem Löschen") == true }, "deleted a moment after typing and brought back after a restart, it has the last words")
    }

    /// One Pippa's own folders, as the app has them side by side.
    struct Home {
        let place: URL
        var conversations: URL { place.appendingPathComponent("conversations", isDirectory: true) }
        var sessions: URL { place.appendingPathComponent("pi-sessions", isDirectory: true) }
        var held: URL { place.appendingPathComponent("deleted-conversations", isDirectory: true) }
        var bin: URL { place.appendingPathComponent("trash", isDirectory: true) }

        init(_ place: URL) {
            self.place = place
            for url in [conversations, sessions, bin] { try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        }

        /// What the next launch would find if Pippa ended now.
        func copy() -> Home {
            let other = place.deletingLastPathComponent().appendingPathComponent(UUID().uuidString, isDirectory: true)
            try? FileManager.default.copyItem(at: place, to: other)
            return Home(other)
        }

        @MainActor func chat() async -> ChatModel {
            let bin = bin
            let chat = ChatModel(store: ConversationStore(folder: conversations, sessions: sessions, trash: { try FileManager.default.moveItem(at: $0, to: bin.appendingPathComponent($0.lastPathComponent)) }))
            chat.undoManager = { nil }
            chat.releasePi = { _ in }
            for _ in 0..<200 where !chat.isLoaded { try? await Task.sleep(for: .milliseconds(10)) }
            return chat
        }

        /// Pippa as she starts. What she shows, and what lies where afterwards.
        @MainActor func launch() async -> ChatModel {
            let chat = await chat()
            await chat.offerEarlierDeletions()
            await chat.filing?.value
            chat.store.flush()
            return chat
        }

        func names(_ folder: URL) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }
        func text(_ file: URL) -> String { (try? String(contentsOf: file, encoding: .utf8)) ?? "" }
        @MainActor func saved(_ id: String) -> [String] {
            shape((try? JSONDecoder().decode(Conversation.self, from: Data(contentsOf: conversations.appendingPathComponent("\(id).json"))))?.messages)
        }
    }

    /// Pi's session with these turns, and the text of the file.
    @discardableResult
    static func session(_ messages: [ChatMessage], id: String, to file: URL) -> String {
        let stamp = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        var last = Date()
        let lines = ["{\"type\":\"session\",\"id\":\"\(id)\",\"cwd\":\"/tmp\"}"] + messages.map { message in
            last = message.asked?.addingTimeInterval(0.1) ?? last.addingTimeInterval(1)
            return "{\"type\":\"message\",\"timestamp\":\"\(last.formatted(stamp))\",\"message\":{\"role\":\"\(message.role.rawValue)\",\"content\":\"\(message.text)\"}}"
        }
        let text = lines.joined(separator: "\n") + "\n"
        try? text.write(to: file, atomically: true, encoding: .utf8)
        return text
    }

    static func ended(_ chat: ChatModel) async { for _ in 0..<400 where chat.isAnswering { try? await Task.sleep(for: .milliseconds(10)) } }

    /// The old turn is on disk, whole, until the new answer has a word: quit or crash at any moment before.
    private static func quitting(_ check: (Bool, String) -> Void) async {
        let home = Home(Pippa.supportDirectory.deletingLastPathComponent().appendingPathComponent("turns", isDirectory: true))
        let old = [asked("Erste Frage", 120), answered("Erste Antwort"), asked("Alte Frage", 60), answered("Alte Antwort"), asked("Danach", 30), answered("Auch weg")]
        let mac = home.sessions.appendingPathComponent("2026_edit.jsonl"), online = home.sessions.appendingPathComponent("2026_edit_online-abc.jsonl")
        let whole = session(old, id: "edit", to: mac), other = session(Array(old[2...3]), id: "edit_online-abc", to: online)
        let chat = await home.chat()
        chat.conversations = [Conversation(id: "edit", title: "Bearbeitet", updated: Date(), messages: old)]
        chat.currentID = "edit"
        chat.save("edit")

        var waiting: Home?, begun: Home?
        chat.piSender = { _, _, emit in
            // Her AI is still starting. Then a first word, and Pi writes its own file on.
            chat.store.flush()
            waiting = home.copy()
            if let handle = try? FileHandle(forWritingTo: mac) { _ = try? handle.seekToEnd(); try? handle.write(contentsOf: Data("{\"type\":\"message\",\"new\":true}\n".utf8)); try? handle.close() }
            emit(.textDelta("Neue Antwort"))
            try? await Task.sleep(for: .milliseconds(300))
            chat.store.flush()
            begun = home.copy()
        }
        chat.edit(old[2]); chat.draft = "Neue Frage"
        chat.send()
        chat.store.flush()
        let atOnce = home.copy()
        await ended(chat)
        chat.store.flush()
        func start(_ found: Home?) async -> (shown: [String], mac: String, online: String, left: [String], offered: Int) {
            guard let home = found?.copy() else { return ([], "", "", [], 0) }
            let next = await home.launch()
            return (shape(next.conversations.first { $0.id == "edit" }?.messages), home.text(home.sessions.appendingPathComponent(mac.lastPathComponent)),
                    home.text(home.sessions.appendingPathComponent(online.lastPathComponent)), home.names(home.held) + home.names(home.bin), next.deletions.count)
        }
        for (name, found) in [("right after sending", await start(atOnce)), ("while it waits for its first word", await start(waiting))] {
            check(found.shown == shape(old) && found.mac == whole && found.online == other && found.left.isEmpty && found.offered == 0,
                  "Pippa ends \(name) an edited question: the next launch has the old turn, here (\(found.shown)) and in Pi's sessions (\(found.mac == whole), \(found.online == other)), and nothing left over (\(found.left), \(found.offered))")
        }
        let new = ["Erste Frage", "Erste Antwort", "Neue Frage", "Neue Antwort"], after = await start(begun)
        check(after.shown == new && after.mac.contains("Erste Antwort") && after.mac.contains("\"new\":true") && !after.mac.contains("Alte Frage") && after.online.isEmpty && after.left.isEmpty,
              "Pippa ends after the first word: the next launch has the new turn (\(after.shown)), and Pi has forgotten the old one (\(after.left))")
        // Between the two steps: the new conversation is saved, the old session not yet let go. Also long after.
        if let waiting, let begun {
            let between = waiting.copy()
            try? FileManager.default.removeItem(at: between.conversations.appendingPathComponent("edit.json"))
            try? FileManager.default.copyItem(at: begun.conversations.appendingPathComponent("edit.json"), to: between.conversations.appendingPathComponent("edit.json"))
            let found = await start(between)
            check(found.shown == new && !found.mac.contains("Alte Frage") && found.left == [mac, online].map(\.lastPathComponent).sorted(), "Pippa ends between saving the new turn and letting go of the old: the new one stays, with the session that belongs to it, and the old one is in the Trash (\(found.shown), \(found.left))")
            let late = waiting.copy()
            for name in late.names(late.held) { try? FileManager.default.setAttributes([.creationDate: Date().addingTimeInterval(-86_400)], ofItemAtPath: late.held.appendingPathComponent(name).path) }
            let next = await start(late)
            check(next.shown == shape(old) && next.mac == whole && next.online == other && next.left.isEmpty, "a day later the old turn still comes back whole, and nothing of it is in the Trash (\(next.left))")
        }

        // Nothing came: everything is as before, on disk too.
        session(old, id: "edit", to: mac); session(Array(old[2...3]), id: "edit_online-abc", to: online)
        chat.conversations = [Conversation(id: "edit", title: "Bearbeitet", updated: Date(), messages: old)]
        chat.save("edit")
        chat.piSender = { _, _, _ in
            // Pi made a new session for the one that had nothing left, and wrote into the other.
            session([asked("Neue Frage", 0)], id: "edit_online-abc", to: home.sessions.appendingPathComponent("2027_edit_online-abc.jsonl"))
            throw PiSession.Failure.model("Kaputt")
        }
        chat.edit(old[2]); chat.draft = "Neue Frage"
        chat.send()
        await ended(chat)
        await chat.filing?.value
        chat.store.flush()
        check(chat.current?.messages == old && home.saved("edit") == shape(old) && home.text(mac) == whole && home.text(online) == other && home.names(home.sessions) == [mac, online].map(\.lastPathComponent).sorted() && home.names(home.held).isEmpty,
              "nothing came of the new question: every file is as it was (\(home.names(home.sessions)), \(home.names(home.held)))")
        check(chat.draft == "Neue Frage" && chat.editScope?.index == 2 && chat.problem == "Kaputt", "its words wait in the message field, still as an edit")

        // No room to put the old session aside: nothing is asked and nothing is lost.
        chat.problem = nil
        try? FileManager.default.removeItem(at: home.held)
        try? Data().write(to: home.held)
        var went = false
        chat.piSender = { _, _, emit in went = true; emit(.textDelta("Neue Antwort")) }
        chat.send()
        await ended(chat)
        chat.store.flush()
        check(!went && chat.current?.messages == old && home.text(mac) == whole && chat.problem != nil && chat.draft == "Neue Frage", "when the old session cannot be put aside, nothing is asked, nothing is lost and she says why (\(chat.problem ?? "-"))")
        chat.problem = nil
        try? FileManager.default.removeItem(at: home.held)
    }

    /// Once the new answer has a word, the new turn stays with all that follows it. Before that, everything comes back.
    private static func following(_ check: (Bool, String) -> Void) async {
        for stops in [false, true] {
            let old = [asked("Alte Frage", 60), answered("Alte Antwort")]
            let stage = Stage(old, answering: false), chat = stage.chat
            defer { chat.composer = ShareComposer(); chat.problem = nil; stage.close() }
            await stage.wait(0.4)
            chat.piSender = { _, _, emit in
                emit(.textDelta("Neue Antwort, schon gelesen."))
                emit(.userMessage("Und noch etwas"))
                if stops { chat.stop(); return }
                throw PiSession.Failure.model("Verbindung weg")
            }
            chat.edit(old[0]); chat.draft = "Neue Frage"; chat.send()
            _ = await stage.holds { !chat.isAnswering }
            let now = shape(chat.current?.messages)
            check(Array(now.prefix(3)) == ["Neue Frage", "Neue Antwort, schon gelesen.", "Und noch etwas"] && chat.draft.isEmpty,
                  "\(stops ? "Stop" : "a failure") after a follow-up: what was read of the new turn stays (\(now), field “\(chat.draft)”)")
        }
        let old = [asked("Alte Frage", 60), answered("Alte Antwort")]
        let stage = Stage(old, answering: false), chat = stage.chat
        defer { chat.composer = ShareComposer(); chat.problem = nil; stage.close() }
        await stage.wait(0.4)
        chat.piSender = { _, _, emit in emit(.userMessage("Und noch etwas")); throw PiSession.Failure.model("Verbindung weg") }
        chat.edit(old[0]); chat.draft = "Neue Frage"; chat.send()
        _ = await stage.holds { !chat.isAnswering }
        check(shape(chat.current?.messages) == shape(old) && chat.draft.contains("Neue Frage") && chat.draft.contains("Und noch etwas"),
              "a failure before the first word brings the old turn back and all the new words into the field (\(shape(chat.current?.messages)), “\(chat.draft)”)")
    }

    private static func stoppedAtOnce(_ check: (Bool, String) -> Void) async {
        let old = [asked("Alte Frage", 60), answered("Alte Antwort")]
        let stage = Stage(old, answering: false), chat = stage.chat
        defer { chat.composer = ShareComposer(); stage.close() }
        await stage.wait(0.4)
        var went = false
        chat.piSender = { _, _, emit in went = true; emit(.textDelta("Doch noch ein Wort")) }
        chat.edit(old[0]); chat.draft = "Neue Frage"; chat.send(); chat.stop()
        _ = await stage.holds { !chat.isAnswering }
        check(!went && shape(chat.current?.messages) == shape(old) && chat.draft == "Neue Frage", "Stop right after sending an edit: nothing is asked and the old turn is back (asked: \(went), \(shape(chat.current?.messages)), field “\(chat.draft)”)")
        // The same for a question that replaces nothing: it stays, marked as stopped.
        chat.composer = ShareComposer(text: "Noch eine"); went = false
        chat.send(); chat.stop()
        _ = await stage.holds { !chat.isAnswering }
        check(!went && chat.current?.messages.count == 4 && chat.current?.messages.last?.stopped == true, "Stop right after an ordinary question asks nothing either (asked: \(went))")
    }

    private static func fromFurtherUp(_ check: (Bool, String) -> Void) async {
        let long = Array(repeating: "Die Hausverwaltung nennt eine Nachzahlung von **184,37 €**, zahlbar innerhalb von vier Wochen nach dem Zugang der Abrechnung.", count: 20).joined(separator: "\n\n")
        for edits in [true, false] {
            let old = [asked("Eins", 90), answered(long), asked("Zwei", 60), answered(long), asked("Drei", 30), answered(long)]
            let stage = Stage(old, answering: false), chat = stage.chat
            defer { chat.composer = ShareComposer(); stage.close() }
            await stage.wait(1.4)
            stage.scrollUp(500)
            await stage.wait(0.3)
            let away = stage.below
            chat.piSender = { _, _, emit in for _ in 0..<12 { emit(.textDelta("Ein neuer Absatz mit etwas mehr Text darin.\n\n")); await stage.wait(0.06) }; await stage.wait(1) }
            if edits { chat.edit(old[2]) }
            chat.draft = "Neue Frage"; chat.send()
            await stage.wait(1.6)
            check(away > 100 && stage.below <= 1, "\(edits ? "an edited" : "a new") question sent from further up: the page goes to its answer (\(Int(away)) → \(Int(stage.below)) below)")
            _ = await stage.holds { !chat.isAnswering }
        }
    }

    /// Everything a view says to VoiceOver, with its place on the screen.
    static func said(in view: NSView?) -> [(words: String, frame: NSRect)] {
        NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true as NSNumber, with: "AXEnhancedUserInterface")
        func get(_ object: NSObject, _ name: String) -> Any? { object.responds(to: NSSelectorFromString(name)) ? object.value(forKey: name) : nil }
        var seen: Set<ObjectIdentifier> = [], open: [NSObject] = [view].compactMap(\.self), found: [(String, NSRect)] = []
        while let object = open.popLast() {
            guard seen.insert(ObjectIdentifier(object)).inserted else { continue }
            let frame = get(object, "accessibilityFrame") as? NSRect ?? .zero
            for name in ["accessibilityLabel", "accessibilityValue"] { if let words = get(object, name) as? String, !words.isEmpty { found.append((words, frame)) } }
            open += (object as? NSView)?.subviews ?? []
            open += ((get(object, "accessibilityChildren") as? [Any]) ?? []).compactMap { $0 as? NSObject }
        }
        return found
    }

    private static func inTheIsland(_ check: (Bool, String) -> Void) async {
        let chat = ChatModel.shared, island = Island.shared, resting = island.status
        Snapshots.reset()
        chat.showSample([Conversation(id: "check", title: "Check", updated: Date(), messages: [asked("Hallo", 5), ChatMessage(role: .assistant, text: "")])], current: "check", answering: true)
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 420, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: IslandPanelView(island: island, chat: chat, setup: .shared, approvals: .shared, edge: IslandEdge()))
        window.orderFrontRegardless()
        defer { island.showForSnapshot(resting); chat.composer = ShareComposer(); chat.offeredSteps = nil; chat.startForCheck = nil; window.orderOut(nil); window.contentView = nil }
        func wait(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)); window.contentView?.layoutSubtreeIfNeeded() }
        func shows(_ words: String) -> Bool { said(in: window.contentView).contains { $0.words.contains(words) } }
        await wait(0.5)
        var redraws = 0
        let watch = chat.objectWillChange.sink { redraws += 1 }
        for index in 1...20 { chat.apply(.textDelta("Wort\(index) "), in: "check"); await wait(0.05) }
        await wait(0.6)
        check(shows("Wort20"), "the open island shows the words as she writes them (Wort1: \(shows("Wort1 ")), Wort20: \(shows("Wort20")))")
        check(redraws <= 2, "and the chat window is not redrawn for them (\(redraws) times)")
        watch.cancel()

        // The answer is there: the same steps as in the window, and a click does the same.
        var answer = answered("Du musst den Betrag bis zum 15. November \(Calendar.current.component(.year, from: Date()) + 1) überweisen.\n\n| Jahr | Heizung |\n|---|---:|\n| 2023 | 744 € |\n| 2024 | 780 € |\n| 2025 | 812 € |")
        answer.checkedDates = ["15. November \(Calendar.current.component(.year, from: Date()) + 1)"]
        chat.showSample([Conversation(id: "check", title: "Check", updated: Date(), messages: [asked("Was kostet die Heizung?", 5), answer])], current: "check", answering: false)
        chat.offerNextSteps(in: "check")
        island.showForSnapshot(island.status, fresh: answer.id)
        await wait(0.5)
        let inWindow = chat.nextSteps(under: answer.id).map(\.title), inIsland = IslandNextSteps.steps(for: answer, in: "check").map(\.title)
        check(inWindow.count == 2 && inWindow == inIsland && inWindow.allSatisfy(shows), "the island offers the same steps as the window (\(inWindow) / \(inIsland))")
        var sent: [String] = []
        chat.startForCheck = { _, text, _ in sent.append(text) }
        let steps = chat.nextSteps(under: answer.id)
        if let remind = steps.first(where: { $0.kind == .reminder }) { island.take(remind) }
        check(sent.isEmpty && chat.draft.contains("15. November") && chat.along.quotes.count == 1, "a step that changes something waits in the message field of the window, which shows the chip that goes along (“\(chat.draft)”, \(chat.along.quotes))")
        chat.composer = ShareComposer()
        if let chart = steps.first(where: { $0.kind == .chart }) { island.take(chart) }
        check(sent.count == (SetupModel.shared.canAnswer ? 1 : 0), "one that only reads goes out from there (\(sent), can answer: \(SetupModel.shared.canAnswer))")
    }

    private final class Mute: ReadingVoice {
        var stops = 0
        func read(_ parts: [String], language: String?, ended: @escaping @MainActor () -> Void) -> Bool { true }
        func stop() { stops += 1 }
    }

    /// Only what stands in the conversation on screen is read aloud, and only as it stands there.
    private static func stillThere(_ check: (Bool, String) -> Void) async {
        let reader = ReadAloud.shared, saved = reader.voice
        defer { reader.stop(); reader.voice = saved }
        let draft = "Hier ist er:\n\n```mail\nBetreff: Heizung\n\nGuten Tag\n```\n\n- [ ] Zählerstand ablesen"
        let ends: [(String, (ChatModel, [ChatMessage]) -> Void)] = [
            ("Ask Again", { chat, _ in chat.retry() }),
            ("an edited question", { chat, old in chat.edit(old[0]); chat.draft = "Neue Frage"; chat.send() }),
            ("a tick in the answer", { chat, old in chat.tick(0, done: true, in: old[1].id) }),
            ("deleting the conversation", { chat, _ in chat.delete("check") }),
            ("another conversation", { chat, _ in chat.select("other") }),
            ("a new conversation", { chat, _ in chat.newConversation() }),
        ]
        for (name, act) in ends {
            let voice = Mute()
            reader.voice = voice
            let old = [asked("Alte Frage", 60), answered(draft)], chat = ChatModel.shared, pi = chat.piSender
            Snapshots.reset()
            // No window is needed for it to end.
            chat.showSample([Conversation(id: "check", title: "Check", updated: Date(), messages: old), Conversation(id: "other", title: "Other", updated: Date(), messages: [asked("Etwas anderes", 90)])],
                            current: "check", answering: false)
            chat.piSender = { _, _, emit in emit(.textDelta("Neu.")); try? await Task.sleep(for: .milliseconds(200)) }
            chat.readAloud(old[1])
            let reads = reader.message == old[1].id
            act(chat, old)
            for _ in 0..<20 where reader.message != nil { try? await Task.sleep(for: .milliseconds(10)) }
            check(reads && reader.message == nil && voice.stops == 1, "\(name) ends reading aloud (stopped \(voice.stops) times)")
            reader.stop()
            await ended(chat)
            chat.piSender = pi; chat.composer = ShareComposer(); chat.problem = nil; chat.undoDeletion()
        }
        // Something else in the conversation changes: she reads on. And Stop is in the row of the answer, nowhere else.
        let old = [asked("Alte Frage", 60), answered(draft)], stage = Stage(old, answering: false)
        reader.voice = Mute()
        defer { stage.close() }
        await stage.wait(0.6)
        stage.chat.readAloud(old[1])
        stage.chat.update(old[1].id, in: "check") { $0.duration = 4 }
        await stage.wait(0.5)
        let stop = said(in: stage.window.contentView).filter { $0.words == T("Stop reading aloud", table: "Answers") }
        let bottom = stage.texts.last.map { stage.window.convertToScreen($0.convert($0.bounds, to: nil)).minY } ?? 0
        check(reader.message == old[1].id && stop.count == 1 && (stop.first?.frame.maxY ?? .infinity) <= bottom + 1,
              "a change beside the text does not end it, and its one Stop button is in the row below the answer, not over the text (\(stop.count))")
    }

    /// Offered while the AI on this Mac was in use, clicked when an online AI without Mac access is.
    private static func otherAI(_ check: (Bool, String) -> Void) async {
        let settings = SettingsModel.shared, saved = (settings.inferenceSettings, settings.activeDestination)
        var answer = answered("Du musst den Betrag bis zum \(deadlineForTurns) überweisen. Einwände sind zwölf Monate lang möglich.\n\n| Jahr | Heizung |\n|---|---:|\n| 2023 | 744 € |\n| 2024 | 780 € |\n| 2025 | 812 € |")
        answer.checkedDates = [deadlineForTurns]
        let stage = Stage([asked("Was steht in der Abrechnung?", 60), answer], answering: false), chat = stage.chat
        var sent: [String] = []
        chat.startForCheck = { _, text, _ in sent.append(text) }
        defer {
            settings.showForSnapshot(saved.0, destination: saved.1)
            chat.startForCheck = nil; chat.dismissReview(); chat.composer = ShareComposer(); chat.problem = nil; chat.offeredSteps = nil; stage.close()
        }
        await stage.wait(0.8)
        // A passage goes along as a chip.
        chat.draft = "Vorweg"
        let focus = chat.composerFocus
        if let text = stage.texts.first {
            stage.window.makeFirstResponder(text)
            text.setSelectedRange((text.string as NSString).range(of: "zwölf Monate"))
            text.askAboutSelection(nil)
        }
        check(chat.draft == "Vorweg" && chat.along.quotes == ["zwölf Monate"] && chat.composerFocus == focus + 1, "asking about a passage adds it as a chip and leaves the words alone (“\(chat.draft)”, \(chat.along.quotes))")
        settings.showForSnapshot(KeyboardChecks.online)
        chat.send()
        check(sent.isEmpty && chat.review?.plan.pieces.contains { $0.text.contains("zwölf Monate") } == true, "an online AI chosen since gets it only through the review (sent: \(sent))")
        chat.dismissReview()
        chat.composer = ShareComposer()

        for kind in [NextStep.Kind.reminder, .chart, .question] {
            settings.showForSnapshot(InferenceSettings())
            chat.composer = ShareComposer()
            chat.offerNextSteps(in: "check")
            chat.offeredSteps?.steps.append(NextStep(kind: .question, title: "Warum 812 €?", action: .send("Warum kostet die Heizung 812 €?")))
            guard let step = chat.nextSteps(under: answer.id).first(where: { $0.kind == kind }) else { check(false, "\(kind) is offered with the AI on this Mac"); continue }
            settings.showForSnapshot(KeyboardChecks.online)
            chat.take(step)
            check(sent.isEmpty && chat.composer.isEmpty && !chat.nextSteps(under: answer.id).contains(step), "\(kind), offered before an online AI without Mac access was chosen, does nothing and goes (sent: \(sent), field “\(chat.draft)”)")
            sent = []
            // The other way round it is judged by the AI on this Mac.
            settings.showForSnapshot(InferenceSettings())
        }
        chat.composer = ShareComposer()
        chat.offerNextSteps(in: "check")
        if let step = chat.nextSteps(under: answer.id).first(where: { $0.kind == .chart }) { chat.take(step) }
        check(sent.count == 1, "with the AI it was offered for, a step still works (\(sent))")
    }

    static let deadlineForTurns = "15. November \(Calendar.current.component(.year, from: Date()) + 1)"

    private static func alreadyThere(_ check: (Bool, String) -> Void) async {
        let chat = ChatModel.shared, deadline = deadlineForTurns
        Snapshots.reset()
        defer { chat.offeredSteps = nil }
        func offers(_ receipt: PippaMCPWriteReceipt?, cards: [ResultCard] = []) -> [String] {
            var one = answered("Du musst die Rechnung bis zum \(deadline) zahlen."), two = answered("Das ist erledigt."), three = answered("Du musst sie bis zum \(deadline) zahlen.")
            one.checkedDates = [deadline]; three.checkedDates = [deadline]
            two.receipts = [receipt].compactMap(\.self); two.cards = cards
            chat.showSample([Conversation(id: "check", title: "Check", updated: Date(), messages: [asked("Was steht im Brief?", 90), one, asked("Erinnere mich daran", 60), two, asked("Und wann war das noch mal?", 30), three])],
                            current: "check", answering: false)
            chat.offerNextSteps(in: "check")
            return chat.nextSteps(under: three.id).filter { $0.kind == .reminder }.map(\.title)
        }
        func receipt(_ action: String, _ name: String, _ outcome: String = "done", undo: String? = nil) -> PippaMCPWriteReceipt {
            var receipt = PippaMCPWriteReceipt(action: action, outcome: outcome, name: name); receipt.undo = undo; return receipt
        }
        check(offers(nil).count == 1, "a deadline without a reminder offers one")
        for made in [receipt("reminderAdd", "Rechnung zahlen (fällig Mo., 15. Nov.)"), receipt("calendarAdd", "Mon, Nov 15, 09:00 – Pay the bill"), receipt("reminderAdd", "Rechnung"), receipt("reminderAdd", "Rechnung (fällig Mo., 15. Nov.)", "unclear")] {
            let left = offers(made)
            check(left.isEmpty, "made earlier in this conversation (\(made.name), \(made.outcome)), it is not offered again: \(left)")
        }
        for other in [receipt("reminderAdd", "Rechnung (fällig Mo., 15. Nov.)", "failed"), receipt("reminderAdd", "Rechnung (fällig Mo., 15. Nov.)", undo: "removed"), receipt("calendarAdd", "Do., 8. Okt., 09:00 – Zahnarzt")] {
            check(offers(other).count == 1, "\(other.name), \(other.undo ?? other.outcome), does not stand in its way")
        }
    }
}
