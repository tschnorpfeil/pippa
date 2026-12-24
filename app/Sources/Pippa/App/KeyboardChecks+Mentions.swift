import AppKit
import PippaCore

/// "@": each reference opened by the server Pi talks to, sources macOS has not allowed, and what Pippa Island sends.
extension KeyboardChecks {
    /// What the reader answers to the arguments a chip carries, as the model reads them: from the line in the prompt.
    private static func open(_ mention: Mention, _ host: PippaMCPHost) async -> (text: String, refused: Bool)? {
        let line = (QuestionContext.prompt(mentions: [mention]) ?? "").split(separator: "\n").last ?? ""
        guard let data = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any], var open = data["open"] as? [String: Any],
              let tool = open.removeValue(forKey: "tool") as? String else { return nil }
        let request: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": tool.replacingOccurrences(of: "mcp__pippa__", with: ""), "arguments": open]]
        guard let reply = await PippaMCPTools(host: host).handle((try? JSONSerialization.data(withJSONObject: request)) ?? Data()),
              let result = ((try? JSONSerialization.jsonObject(with: reply)) as? [String: Any])?["result"] as? [String: Any],
              let text = ((result["content"] as? [[String: Any]])?.first)?["text"] as? String else { return nil }
        return (text, result["isError"] as? Bool == true)
    }

    private static func loaded(_ host: PippaMCPHost) async -> [Mention.Kind: [Mention]] {
        let sources = MentionSources(host: { host }, files: { _ in [] })
        sources.load()
        for _ in 0..<200 where sources.states.values.contains(where: { if case .loading = $0 { true } else { false } }) { try? await Task.sleep(for: .milliseconds(10)) }
        var all = await sources.people("berger")
        for state in sources.states.values { if case .ready(let mentions) = state { all += mentions } }
        return Dictionary(grouping: all, by: \.kind)
    }

    /// Every thing has look-alikes beside it and a word of its own ("mark-…") only its reader shows.
    static func references(_ check: (Bool, String) -> Void) async {
        let now = Date()
        // At ten in the morning: counted from now, late in the evening they ran past midnight.
        let ten = Calendar.current.startOfDay(for: now).addingTimeInterval(36_000)
        func event(_ id: String, _ days: Double, _ mark: String) -> CalendarEvent {
            CalendarEvent(id: id, title: "Zahnarzt", start: ten.addingTimeInterval(days * 86_400), end: ten.addingTimeInterval(days * 86_400 + 1_800), allDay: false, calendar: "Privat", location: mark)
        }
        // Two at the same time, and a series: the same id on three days.
        let events = [event("event-1", 1, "mark-e1"), event("event-2", 1, "mark-e2")] + (3...5).map { event("series", Double($0), "mark-s\($0)") }
        let mails = (1...3).map { MailMessage(subject: "Elternabend", sender: "Schule <\($0)@example.test>", date: now, body: "mark-m\($0)", attachmentNames: [], messageID: "mail-\($0)@example.test") }
        let reminders = (1...60).map { ReminderItem(id: "reminder-\($0)", title: "Miete", list: "Privat", notes: "mark-r\($0)-") }
        let people = [ContactSummary(id: "c1", name: "Anna Berger", emails: ["familie@berger.example"], phones: ["mark-c1"]),
                      ContactSummary(id: "c2", name: "Anna Berger", emails: ["familie@berger.example"], phones: ["mark-c2"]),
                      ContactSummary(id: "c3", name: "Anna Berger", phones: ["mark-c3"]), ContactSummary(id: "c4", name: "Berger", organization: "Anna Berger", phones: ["mark-c4"])]
        struct Page { var title: String, url: String, mark: String }
        // The same address twice, as an online bank has it: only the title tells the pages apart.
        let pages = [Page(title: "Bahnverbindung", url: "https://bahn.example/koeln", mark: "mark-t1"), Page(title: "Konto", url: "https://bank.example/app", mark: "mark-t2"),
                     Page(title: "Überweisung", url: "https://bank.example/app", mark: "mark-t3"), Page(title: "(3) Forum", url: "https://forum.example/", mark: "mark-t4")]
        func front(_ pages: [Page]) -> DemoFrontApp {
            DemoFrontApp(safariTabs: pages.enumerated().map { SafariTab(windowIndex: 1, tabIndex: $0.offset + 1, title: $0.element.title, url: $0.element.url) },
                         safariTabContents: Dictionary(uniqueKeysWithValues: pages.enumerated().map { ("1:\($0.offset + 1)", FrontContent(kind: .page, title: $0.element.title, url: $0.element.url, text: $0.element.mark)) }))
        }
        func host(events: [CalendarEvent], mails: [MailMessage], reminders: [ReminderItem], people: [ContactSummary], pages: [Page]) -> PippaMCPHost {
            let demo = DemoIntegrations(granted: true)
            demo.calendarEvents = events
            demo.sampleMail = nil; demo.inboxMails = mails
            var host = PippaMCPHost(integrations: demo, sheets: DemoSheetReader(granted: true), hostData: DemoHostData(integrations: demo, mails: mails.map {
                MailHeader(subject: $0.subject, sender: $0.sender, date: now, mailbox: "Eingang", preview: "", messageID: $0.messageID)
            }, reminders: reminders, now: now))
            host.front = front(pages); host.contacts = DemoContactsStore(contacts: people)
            return host
        }
        let here = host(events: events, mails: mails, reminders: reminders, people: people, pages: pages)
        let picked = await loaded(here)
        check(Set(picked.keys) == Set(Mention.Kind.allCases) && picked[.reminder]?.count == 60 && picked[.event]?.count == 5 && picked[.person]?.count == 4,
              "\"@\" has people, events, reminders, mails and tabs: \(picked.mapValues(\.count).map { "\($0.key.rawValue) \($0.value)" }.sorted())")
        // The mark each one must show, in the order the stand-ins list them.
        func mark(_ mention: Mention, _ index: Int) -> String {
            switch mention.kind {
            case .event: ["mark-e1", "mark-e2", "mark-s3", "mark-s4", "mark-s5"][index]
            case .reminder: "mark-r\(mention.key.isEmpty ? (mention.open["id"] ?? "-").dropFirst(9) : mention.key.dropFirst(9))-"
            case .mail: "mark-m\(mention.open["message_id"]?.dropFirst(5).prefix(1) ?? "-")"
            case .person: ["mark-c1", "mark-c2", "mark-c3", "mark-c4"][index]
            case .tab: ["mark-t1", "mark-t2", "mark-t3", "mark-t4"][index]
            }
        }
        func marks(_ text: String) -> Set<String> { Set(text.matches(of: /mark-[a-z]\d+/).map { String($0.output) }) }
        for kind in Mention.Kind.allCases {
            let all = picked[kind] ?? []
            var wrong: [String] = []
            for (index, mention) in all.enumerated() {
                let answer = await open(mention, here)
                let wanted = marks(mark(mention, index))
                if answer?.refused != false || marks(answer?.text ?? "") != wanted { wrong.append("\(wanted.sorted()) gave \(marks(answer?.text ?? "").sorted())") }
            }
            check(Set(all.map(\.id)).count == all.count && !all.isEmpty && wrong.isEmpty, "Pippa's reader opens exactly the \(kind.rawValue) picked, and nothing beside it\(wrong.isEmpty ? "" : ": \(wrong.count) of \(all.count) wrong, \(wrong[0])")")
        }

        // Meanwhile: tabs moved and closed, an event was moved to another day, a reminder, a contact and a mail are gone.
        let moved = [Page(title: "Depot", url: "https://bank.example/depot", mark: "mark-t9"), pages[2], pages[0], Page(title: "(4) Forum", url: "https://forum.example/", mark: "mark-t4")]
        let later = host(events: [events[1], events[3], event("event-1", 9, "mark-e9")], mails: Array(mails.dropFirst()), reminders: Array(reminders.dropFirst()),
                         people: Array(people.dropFirst()), pages: moved)
        func after(_ kind: Mention.Kind, _ index: Int) async -> (text: String, refused: Bool) {
            guard let mention = picked[kind]?[index] else { return ("not picked", false) }
            return await open(mention, later) ?? ("no answer", false)
        }
        let bahn = await after(.tab, 0), forum = await after(.tab, 3), transfer = await after(.tab, 2)
        check(marks(bahn.text) == ["mark-t1"] && marks(transfer.text) == ["mark-t3"] && marks(forum.text) == ["mark-t4"], "a tab that moved is found again, also when its title counts new messages: \(marks(bahn.text)) \(marks(transfer.text)) \(marks(forum.text))")
        let gone: [(String, (text: String, refused: Bool))] = [("the closed bank tab, with another page at its place and one at its address", await after(.tab, 1)),
            ("the event moved to another day", await after(.event, 0)), ("the deleted day of a series", await after(.event, 2)), ("the deleted reminder", await after(.reminder, 0)),
            ("the deleted contact, whose name others share", await after(.person, 0)), ("the deleted mail", await after(.mail, picked[.mail]?.firstIndex { $0.open["message_id"] == mails[0].messageID } ?? 0))]
        for (name, answer) in gone {
            check(answer.refused && marks(answer.text).isEmpty && answer.text.contains("\"read\":false"), "\(name) is said to be gone, never replaced by a neighbour\(answer.refused ? "" : ": \(marks(answer.text).sorted())")")
        }
    }

    /// The stand-ins grant access the moment they are asked: what is still "not determined" was never asked.
    static func asksNothing(_ check: (Bool, String) -> Void, _ root: URL) async {
        let demo = DemoIntegrations(granted: false), front = DemoFrontApp(access: .notDetermined), contacts = DemoContactsStore(access: .notDetermined)
        var host = PippaMCPHost(integrations: demo, sheets: DemoSheetReader(granted: false), hostData: DemoHostData(integrations: demo))
        host.front = front; host.contacts = contacts
        let chat = await chat(root, "asks"), sources = MentionSources(host: { host }, files: { _ in [] })
        var shown = sample
        shown[1].messages[0].files = ["/x/Rechnung.pdf"]
        chat.replaceForSnapshot(shown, current: "k1", answering: false)
        let menu = ComposerMenu(chat: chat, sources: sources)
        func untouched() async -> [MentionSources.Source] {
            var left: [MentionSources.Source] = []
            if await contacts.access(ask: false) == .notDetermined { left.append(.people) }
            for (source, integration) in [(MentionSources.Source.events, Integration.calendar), (.reminders, .reminders), (.mail, .mail)] where await demo.access(integration) == .notDetermined { left.append(source) }
            if await front.frontAccess(FrontApp(name: "Safari", bundleID: FrontApp.safari, pid: 0), ask: false) == .notDetermined { left.append(.tabs) }
            return left
        }
        func locked() -> [PickRow] { menu.sections.rows.filter(\.locked) }
        func waits(_ until: () -> Bool) async -> Bool {
            for _ in 0..<200 { if until() { return true }; try? await Task.sleep(for: .milliseconds(10)) }
            return false
        }
        for text in ["@", "@a", "@an", "@ann"] { menu.update(text, cursor: text.count); try? await Task.sleep(for: .milliseconds(30)) }
        menu.close()
        // A file of the conversations is there to choose before the line.
        menu.update("@", cursor: 1)
        check(await waits { !locked().isEmpty && !menu.loading } && locked().count == 1 && menu.sections.rows.last?.locked == true && menu.sections.rows.count > 1,
              "\"@\" says in one last line what is not allowed yet: \(locked().map(\.title))")
        check(menu.chosen == menu.sections.rows.first?.id && menu.sections.rows.first?.locked == false, "and what is chosen at first is something that can go along")
        check(await untouched() == MentionSources.Source.allCases, "and by itself never makes macOS ask")
        let words = "Wir sind @home"
        menu.update(words, cursor: words.count)
        try? await Task.sleep(for: .milliseconds(200))
        check(!menu.isOpen && menu.chosen == nil, "\"\(words)\" matches nothing: the list closes, and Return is the question's own: \(menu.chosen ?? "-")")
        menu.close()
        chat.replaceForSnapshot([], current: nil, answering: false)
        menu.update("@", cursor: 1)
        check(await waits { !locked().isEmpty && !menu.loading } && menu.chosen == nil, "with nothing else to offer the line is there, and still not chosen: \(menu.chosen ?? "-")")
        // From here on only the person's own steps.
        if let line = locked().first, locked().count == 1 { menu.run(line) }
        check(await waits { locked().count == 5 } && menu.isOpen && menu.chosen == nil, "choosing the line shows each of the five, none of them chosen: \(locked().map(\.title))")
        menu.step(1); menu.step(1); menu.step(-1)
        check(await untouched() == MentionSources.Source.allCases, "looking at them and moving through them asks nothing either")
        if let row = menu.sections.rows.first(where: { $0.id == "allow|events" }) { menu.run(row) }
        check(await waits { if case .ready = sources.states[.events] { true } else { false } }, "choosing Calendar opens it")
        check(await untouched() == [.people, .reminders, .mail, .tabs], "and only that one was asked for")
        menu.close()
    }

    /// Pippa Island shows the words and the files. What the window's field has beside them stays there.
    static func island(_ check: (Bool, String) -> Void, _ root: URL) async {
        let chat = await chat(root, "island")
        var sent: [(id: String, outgoing: PiSession.Outgoing)] = []
        chat.startForCheck = { id, _, outgoing in sent.append((id, outgoing)) }
        let chips = QuestionContext(mentions: [mail], quotes: ["Am 31. Oktober."], skill: SkillUse(name: "brief-verstehen", title: "x")), file = URL(fileURLWithPath: "/x/Miete.pdf")
        for (name, target) in [("the open conversation", "k1"), ("another conversation", "k2"), ("a new conversation", nil as String?)] {
            chat.replaceForSnapshot(sample, current: "k1", answering: false)
            chat.composer = ShareComposer(text: "Wie warm wird es?", files: [file], context: chips)
            sent = []
            chat.sendFromIsland(following: target)
            let outgoing = sent.first?.outgoing
            chat.select("k1")
            check(sent.count == 1 && outgoing == .local(ChatModel.prompt("Wie warm wird es?", files: [file.path], frontApp: nil)) && (target == nil || sent.first?.id == target)
                  && chat.composer == ShareComposer(context: chips),
                  "a question from Pippa Island to \(name) takes only its words and files; the chips wait in the window")
        }
        sent = []
        chat.replaceForSnapshot(sample, current: "k1", answering: false)
        chat.composer = ShareComposer(context: chips)
        chat.sendFromIsland(following: "k1")
        check(sent.isEmpty && !chat.hasIslandQuestion && chat.composer.context == chips, "chips alone are no question in Pippa Island, which does not show them")
        // Text selected in another app is a chip the island does show: it goes along, the window's chips still do not.
        SetupModel.shared.showForSnapshot(.ready(adoptedFrom: nil))
        let shared = ChatModel.shared, selection = IslandSelection.shared
        shared.startForCheck = { id, _, outgoing in sent.append((id, outgoing)) }
        for (name, own) in [("Return", true), ("a button", false)] {
            shared.showSample(sample, current: "k1", answering: false)
            shared.composer = ShareComposer(text: "Bitte höflicher", context: chips)
            selection.show(.text(IslandSnapshots.selected("Schick mir das sofort.")))
            sent = []
            if own { Island.shared.send() } else { selection.run(.shorten) }
            let prompt = sent.first.map { if case .local(let text) = $0.outgoing { text } else { "" } } ?? ""
            shared.select("k1")
            check(sent.count == 1 && prompt.contains("Bitte höflicher") && prompt.contains("Schick mir das sofort."),
                  "\(name) in Pippa Island takes the text selected in another app along, which the island shows")
            check(!prompt.contains("31. Oktober") && !prompt.contains("SECRET-ID") && !prompt.contains("/skill") && shared.composer == ShareComposer(context: chips),
                  "and leaves the chips it does not show in the window (\(name)): \(shared.composer.context.quotes)")
        }
        selection.show(.nothing)
        shared.startForCheck = nil; shared.composer = ShareComposer()
        shared.showSample([], current: nil, answering: false)
        for (name, along) in [("a quote", QuestionContext(quotes: ["Am 31. Oktober."])), ("something picked with @", QuestionContext(mentions: [mail]))] {
            chat.replaceForSnapshot(sample, current: "k1", answering: false)
            chat.composer = ShareComposer(text: "Passt das?", context: along)
            chat.select("k2", carryingIslandDraft: true)
            let there = chat.composer
            chat.select("k1")
            check(there.isEmpty && chat.composer == ShareComposer(text: "Passt das?", context: along), "opening another conversation from Pippa Island leaves a draft with \(name) where it is")
        }
    }
}
