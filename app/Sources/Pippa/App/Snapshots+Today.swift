import AppKit
import PippaCore
import SwiftUI

/// The start page and For You.
extension SnapshotArea {
    static let today = SnapshotArea("today") {
        let chat = ChatModel.shared, setup = SetupModel.shared
        @MainActor func today(_ day: Day?, matters: [ProactiveMatter] = [], isSettled: Bool = true) {
            if !matters.isEmpty { ProactivityCoordinator.shared.configureForSnapshot(openMatters: matters) }
            TodayModel.shared.day.show(.on, day: day, isSettled: isSettled)
        }
        @MainActor func forYou(_ matters: [ProactiveMatter], snoozed: [ProactiveMatter] = [], tasks: [TaskOverview]? = nil, couldNotRead: Bool = false) {
            ProactivityCoordinator.shared.configureForSnapshot(openMatters: matters, snoozedMatters: snoozed, couldNotRead: couldNotRead)
            Snapshots.showTasks(tasks ?? Snapshots.sampleAutomatic())
        }
        @MainActor func desk(_ name: String, width: CGFloat = 1240, height: CGFloat = 860, prepare: @escaping @MainActor () -> Void) -> SnapshotScene {
            SnapshotScene(name, size: NSSize(width: width, height: height), prepare: prepare) { ChatView(chat: chat, setup: setup, showingForYou: true) }
        }
        return [
            // Nothing Pippa may show: the start page as it always was.
            .chat("welcome"),
            // Called from Mail or Safari: the open email or page is the first suggestion.
            .chat("welcome-from-mail") { chat.frontApp = "Mail"; today(Snapshots.sampleDay()) },
            .chat("welcome-from-safari") { chat.frontApp = "Safari" },
            .chat("today-full") { today(Snapshots.sampleDay()) },
            .chat("today-now") { today(Snapshots.sampleDay(minute: 13 * 60 + 52)) },
            .chat("today-invited") { today(Snapshots.sampleDay(invited: true)) },
            .chat("today-invited-narrow", width: 640, height: 760) { today(Snapshots.sampleDay(matters: [], events: [], reminders: [], invited: true)) },
            .chat("today-one") { today(Snapshots.sampleDay(minute: 17 * 60, matters: [], reminders: [])) },
            .chat("today-quiet") { today(Snapshots.sampleDay(minute: 20 * 60, matters: [], events: [], reminders: [])) },
            .chat("today-failed") { today(Snapshots.sampleDay(matters: [], failed: true)) },
            .chat("today-waiting") { today(nil, isSettled: false) },
            .chat("today-slow") { today(nil) },
            .chat("today-asks") { TodayModel.shared.day.show(.asks) },
            .chat("today-long") { today(Snapshots.sampleDay(long: true)) },
            .chat("today-narrow", width: 640, height: 760) { today(Snapshots.sampleDay(long: true)) },
            .chat("today-wide", width: 1800, height: 1100) { today(Snapshots.sampleDay()) },
            .chat("today-short", width: 900, height: 480) { today(Snapshots.sampleDay()) },
            SnapshotScene("today-offer", size: NSSize(width: 776, height: 220), chrome: false, fits: true, prepare: {
                chat.showSample([Conversation(id: "weather", title: "Weather in Cologne", updated: Date(), messages: [
                    ChatMessage(role: .user, text: "Weather in Cologne tomorrow?"), ChatMessage(role: .assistant, text: "Dry, 6 to 11 °C."),
                ])], current: "weather", answering: false)
                TodayModel.shared.showForSnapshot(offer: .init(question: "Weather in Cologne tomorrow?", schedule: .weekdays(hour: 8, minute: 15), conversation: "weather"))
            }) { Composer(chat: chat, setup: setup).background(Color(nsColor: Theme.chatTint)) },
            SnapshotScene("today-offer-editor", size: NSSize(width: 540, height: 640), chrome: false) {
                TaskEditor(seed: .new(goal: "Weather in Cologne tomorrow?", schedule: .weekdays(hour: 8, minute: 15)), onDismiss: {})
            },
            SnapshotScene("today-settings", size: NSSize(width: 560, height: 400), chrome: false, fits: true) { StartPageSettings().padding(Space.x3).frame(width: 560) },
            // For You: first visit, then every state of a morning.
            desk("for-you-off", height: 1180) { forYou([], tasks: []) },
            desk("for-you-morning") { forYou(Snapshots.sampleMatters(), snoozed: Snapshots.sampleSnoozed()) },
            desk("for-you-one") { forYou(Array(Snapshots.sampleMatters().suffix(1))) },
            desk("for-you-empty") { forYou([]) },
            SnapshotScene("tasks", size: NSSize(width: 900, height: 2300), prepare: { forYou([], tasks: Snapshots.sampleTasks() + Snapshots.sampleAutomatic()) }) { ProactiveDeskView(chat: chat, setup: setup, tab: .tasks) },
            SnapshotScene("tasks-narrow", size: NSSize(width: 460, height: 2600), prepare: { forYou([], tasks: Snapshots.sampleTasks() + Snapshots.sampleAutomatic()) }) { ProactiveDeskView(chat: chat, setup: setup, tab: .tasks) },
            SnapshotScene("tasks-empty", size: NSSize(width: 900, height: 860), prepare: { forYou([], tasks: []) }) { ProactiveDeskView(chat: chat, setup: setup, tab: .tasks) },
            desk("for-you-many", height: 1180) { forYou(Snapshots.manyMatters()) },
            desk("for-you-failed") { forYou([], couldNotRead: true) },
            desk("for-you-narrow", width: 640) { forYou(Snapshots.manyMatters()) },
            desk("for-you-wide", width: 1800, height: 1000) { forYou(Snapshots.sampleMatters(), snoozed: Snapshots.sampleSnoozed()) },
            SnapshotScene("task-editor", size: NSSize(width: 540, height: 640), chrome: false) { TaskEditor(seed: .new(), onDismiss: {}) },
            SnapshotScene("task-editor-kept", size: NSSize(width: 540, height: 640), chrome: false) { TaskEditor(seed: .edit(Snapshots.sampleAutomatic()[2].task), onDismiss: {}) },
        ]
    }
}

@MainActor
extension Snapshots {
    /// Thursday, 24 December 2026, made up. `minute`: of the day.
    static func sampleDay(minute: Int = 9 * 60 + 30, matters: [ProactiveMatter]? = nil, events: [CalendarEvent]? = nil, reminders: [ReminderItem]? = nil,
                          failed: Bool = false, long: Bool = false, invited: Bool = false) -> Day {
        let calendar = Calendar.current, german = DeskWords.language == "de"
        func at(_ minute: Int, day: Int = 24) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: minute / 60, minute: minute % 60)) ?? Date()
        }
        func event(_ title: String, _ start: Int, _ minutes: Int, day: Int = 24, location: String? = nil, url: String? = nil) -> CalendarEvent {
            CalendarEvent(id: title, title: title, start: at(start, day: day), end: at(start + minutes, day: day), calendar: "Work", location: location, url: url)
        }
        let team = german ? "Teambesprechung" : "Team meeting", dentist = german ? "Zahnarzt" : "Dentist"
        let made = events ?? [
            event(long ? "Quarterly planning with the whole product, design and support organisation, second attempt" : team, 14 * 60, 45, url: "https://us02web.zoom.us/j/123"),
            event(german ? "Elternabend" : "Parents’ evening", 17 * 60 + 30, 90, location: long ? "Primary School at the Old Market, Assembly Hall, Entrance B" : "Schule am Park"),
            event(dentist, 9 * 60 + 30, 45, day: 28, location: "Hauptstraße 12"), event(dentist, 9 * 60 + 30, 45, day: 25, location: "Hauptstraße 12"),
        ]
        // Alone: under way since yesterday.
        var stranger = event("Your account needs attention", events == nil ? 9 * 60 + 35 : 20 * 60, events == nil ? 30 : 22 * 60, day: events == nil ? 24 : 23, url: "https://accounts.google.com.secure-login-session-4711.evil.example/x")
        stranger.selfStatus = .pending
        let due = reminders ?? [
            ReminderItem(id: "1", title: german ? "Parkausweis verlängern" : "Renew the parking permit", list: "Home", due: at(0), priority: "high"),
            ReminderItem(id: "2", title: german ? "Paket abholen" : "Collect the parcel", list: "Home", due: at(0)),
            ReminderItem(id: "3", title: german ? "Heizung ablesen" : "Read the heating meter", list: "Home", due: at(0, day: 22)),
        ]
        let prepared = (matters ?? sampleMatters()).map { matter in
            var matter = matter
            matter.preparedFiles = matter.preparedFiles.map { "/Users/sample/Downloads/" + ($0 as NSString).lastPathComponent }
            matter.updatedAt = at(minute - 40)
            return matter
        }
        let facts = DayFacts(events: failed ? .failed : .items((invited ? [stranger] : []) + made.filter { $0.start < at(0, day: 26) }), reminders: .items(failed ? [] : due), readAt: at(minute))
        return Day.make(facts, matters: prepared, now: at(minute), calendar: calendar, language: DeskWords.language)
    }

    static func sampleTasks() -> [TaskOverview] {
        let german = DeskWords.language == "de", online = TaskAI.online(ShareDestination(key: "sample", label: "OpenAI · GPT-6.1 Terra", provider: "OpenAI"), model: nil, connection: nil)
        func made(_ de: String, _ en: String, change: Bool = false, ai: TaskAI = .thisMac, _ run: (UUID) -> TaskRun) -> TaskOverview {
            let task = PippaTask(title: german ? de : en, goal: german ? de : en, mayChange: change, ai: ai)
            return TaskOverview(task: task, runs: [run(task.id)])
        }
        return [
            made("Angebot an Anna schicken", "Send Anna the offer", change: true, ai: online) {
                TaskRun(task: $0, event: "start", state: .needsYou, question: TaskQuestion(kind: .call(key: "k"), title: german ? "Diese Mail senden?" : "Send this mail?",
                    message: german ? "An: anna@example.test\nBetreff: Angebot\n\nHallo Anna,\n\nanbei das Angebot. Passt dir Freitag um 10 Uhr?" : "To: anna@example.test\nSubject: Offer\n\nHi Anna,\n\nhere is the offer. Does Friday at 10 suit you?",
                    options: german ? ["Nicht senden", "Senden"] : ["Don’t Send", "Send"]))
            },
            made("Zählerstand bei den Stadtwerken eintragen", "Enter the meter reading at the utility", change: true) {
                TaskRun(task: $0, event: "start", state: .needsYou, question: TaskQuestion(kind: .page(.signIn), title: german ? "Bitte melde dich selbst an oder schließ die Prüfung ab" : "Please sign in or finish the check yourself",
                    message: german ? "Zeig die Seite von example.org, erledige es dort und klick dann auf Fertig. Danach macht Pippa weiter. Sie fragt nie nach deinem Passwort." : "Show the page on example.org, do it there, then click Done. Pippa goes on after that. She never asks for your password.",
                    options: [german ? "Fertig" : "Done"], takesText: true, page: "https://example.org/login"))
            },
            made("Fotos vom Umzug sortieren", "Sort the moving photos", change: true) {
                TaskRun(task: $0, event: "start", state: .needsYou, question: TaskQuestion(kind: .pi(key: "k", method: "select"), title: german ? "Nach Tag oder nach Raum?" : "By day or by room?",
                    options: german ? ["Nach Tag", "Nach Raum"] : ["By day", "By room"], takesText: true))
            },
            made("Offene Rechnungen auflisten", "List the open invoices") { TaskRun(task: $0, event: "start", state: .working) },
            made("Hotels in Bremen vergleichen", "Compare hotels in Bremen", ai: online) { TaskRun(task: $0, event: "start", state: .waiting, wait: .ai, wake: Date().addingTimeInterval(900)) },
            made("Verträge auf Fristen prüfen", "Check the contracts for deadlines") {
                TaskRun(task: $0, event: "start", state: .done, result: german ? "**Zwei Verträge laufen bald aus:**\n\n- Internet: kündbar bis 31. Januar (Vertrag.pdf, Seite 2)\n- Fitnessstudio: kündbar bis 15. Februar (Studio.pdf, Seite 1)" : "**Two contracts end soon:**\n\n- Internet: cancel by 31 January (Contract.pdf, page 2)\n- Gym: cancel by 15 February (Gym.pdf, page 1)")
            },
            made("Alte Bildschirmfotos aufräumen", "Tidy up old screenshots", change: true) { TaskRun(task: $0, event: "start", state: .stopped) },
        ]
    }

    static func showTasks(_ tasks: [TaskOverview]) {
        TaskEngine.shared.showSample(tasks, doing: tasks.compactMap(\.latest).first { $0.state == .working }.map { [$0.id: StepLabel.text(tool: "read_document", arguments: #"{"path":"/Rechnung-Oktober.pdf"}"#)] } ?? [:])
    }

    static func manyMatters() -> [ProactiveMatter] {
        let now = Date()
        let files = (1...9).map { index in
            ProactiveMatter(kind: .watchedFile, matterKey: "snapshot-file-\(index)", sourceRef: "snapshot", sourceVersion: "1",
                            title: index == 3 ? "New document: Letter-from-the-tax-office-about-the-advance-payments-for-2027-second-page.pdf" : "New document: Invoice-\(index).pdf",
                            summary: "An invoice from Stadtwerke, \(index * 21).20 €, due on \(index) January.", preparedPrompt: "Look at this.",
                            preparedFiles: [fixture("Rechnung-Oktober.pdf").path], createdAt: now, updatedAt: now.addingTimeInterval(Double(-index) * 900))
        }
        return files + sampleMatters()
    }

    /// Prepared items for For You and the welcome: made-up appointments and a sample invoice.
    static func sampleMatters() -> [ProactiveMatter] {
        let now = Date()
        return [
            ProactiveMatter(kind: .morningBrief, matterKey: "snapshot-brief", sourceRef: "snapshot", sourceVersion: "1",
                            title: "Your Thursday: 3 appointments",
                            summary: "09:30 Dentist, Hauptstraße 12\n13:00 Lunch with Anna\n17:30 Parents’ evening at school\nDue today: renew the parking permit.",
                            preparedPrompt: "Help me plan my Thursday.",
                            createdAt: now.addingTimeInterval(-2 * 3600), updatedAt: now.addingTimeInterval(-2 * 3600)),
            ProactiveMatter(kind: .watchedFile, matterKey: "snapshot-file", sourceRef: "snapshot", sourceVersion: "1",
                            title: "New document: Rechnung-Oktober.pdf",
                            summary: "An invoice from Stadtwerke for October, 84.20 €, due on 30 November.",
                            preparedPrompt: "Look at this invoice and tell me what I need to do.",
                            preparedFiles: [fixture("Rechnung-Oktober.pdf").path],
                            createdAt: now.addingTimeInterval(-40 * 60), updatedAt: now.addingTimeInterval(-40 * 60)),
            ProactiveMatter(kind: .calendarChange, matterKey: "snapshot-calendar", sourceRef: "snapshot", sourceVersion: "1",
                            title: "Team meeting moved to 15:00",
                            summary: "Friday’s team meeting now starts an hour later and moved to room 2.",
                            preparedPrompt: "What changes for my Friday?",
                            createdAt: now.addingTimeInterval(-10 * 60), updatedAt: now.addingTimeInterval(-10 * 60)),
        ]
    }

    static func sampleSnoozed() -> [ProactiveMatter] {
        let tomorrow = Calendar.current.date(bySettingHour: 8, minute: 0, second: 0,
                                             of: Date().addingTimeInterval(86_400)) ?? Date().addingTimeInterval(86_400)
        return [ProactiveMatter(kind: .reminderDue, matterKey: "snapshot-reminder", sourceRef: "snapshot", sourceVersion: "1",
                                title: "Call the landlord about the heating", summary: "", preparedPrompt: "Help me call the landlord.",
                                state: .snoozed, snoozedUntil: tomorrow)]
    }

    /// What starts by itself: a time, a paused one, new mail with an AI, a folder that cannot be read.
    static func sampleAutomatic() -> [TaskOverview] {
        let german = DeskWords.language == "de", soon = Calendar.current.date(bySettingHour: 8, minute: 0, second: 0, of: Date().addingTimeInterval(86_400))
        func made(_ title: String, _ goal: String = "", _ prepares: TaskPrepared? = nil, _ source: TaskTrigger.Source, last: TimeInterval? = nil, next: Date? = nil, paused: Bool = false, failures: Int = 0) -> TaskOverview {
            let task = PippaTask(title: title, goal: goal, mayChange: false, ai: .thisMac, prepares: prepares, trigger: TaskTrigger(source: source, repeats: true))
            let run = last.map { TaskRun(task: task.id, event: "sample", state: .done, result: german ? "Die Hausverwaltung möchte den Zählerstand bis Freitag." : "The landlord wants the meter reading by Friday.", now: Date().addingTimeInterval(-$0)) }
            return TaskOverview(task: task, runs: run.map { [$0] } ?? [], watch: .sample(next: next, failures: failures, paused: paused))
        }
        return [made(german ? "Morgenüberblick" : "Morning Overview", .init(), .morning, .time(.daily(hour: 8, minute: 0)), last: 7200, next: soon),
                made(german ? "Vor Terminen" : "Before Meetings", .init(), .news, .before(minutes: 30), paused: true),
                made(german ? "Post von der Hausverwaltung" : "Mail from the landlord", german ? "Lies neue Mails der Hausverwaltung und sag mir, was ich tun muss." : "Read new mails from the landlord and tell me what I have to do.",
                     nil, .tool("mail_search", arguments: german ? #"{"query":"Hausverwaltung"}"# : #"{"query":"landlord"}"#), last: 1500),
                made(german ? "Rechnungen und Briefe" : "Invoices and letters", .init(), .letters, .path("/Volumes/Archiv/Scans"), failures: 3)]
    }
}
