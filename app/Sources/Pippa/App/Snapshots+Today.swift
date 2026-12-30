import AppKit
import PippaCore
import SwiftUI

/// The start page and For You.
extension SnapshotArea {
    static let today = SnapshotArea("today") {
        let chat = ChatModel.shared, setup = SetupModel.shared
        @MainActor func today(_ day: Day?, matters: [ProactiveMatter] = [], isSettled: Bool = true) {
            if !matters.isEmpty { ProactivityCoordinator.shared.configureForSnapshot(enabled: true, openMatters: matters) }
            TodayModel.shared.day.show(.on, day: day, isSettled: isSettled)
        }
        @MainActor func forYou(_ matters: [ProactiveMatter], snoozed: [ProactiveMatter] = [], routines: [ProactiveRoutine]? = nil, couldNotRead: Bool = false) {
            ProactivityCoordinator.shared.configureForSnapshot(
                enabled: true, openMatters: matters, snoozedMatters: snoozed, routines: routines ?? Snapshots.sampleRoutines(),
                recentRuns: Snapshots.sampleRoutineRuns(), deliveredTodayCount: 1, nextScheduledSummary: RoutineUI.language == "de" ? "Abendvorschau um 18:00" : "Evening Preview at 18:00",
                suggestedTemplates: [.reminderRadar], couldNotRead: couldNotRead)
        }
        @MainActor func paused(_ matters: [ProactiveMatter]) {
            ProactivityCoordinator.shared.configureForSnapshot(enabled: false, openMatters: matters, routines: Snapshots.sampleRoutines(), suggestedTemplates: [.reminderRadar])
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
                RoutineEditorSheet(seed: .learned("Weather in Cologne tomorrow?", .weekdays(hour: 8, minute: 15)), onDismiss: {})
            },
            SnapshotScene("today-offer-editor-local", size: NSSize(width: 540, height: 640), chrome: false) {
                RoutineEditorSheet(seed: .edit(Snapshots.sampleRoutines().first { $0.executionMode == .localAIReadOnly } ?? Snapshots.sampleRoutines()[0]), onDismiss: {})
            },
            SnapshotScene("today-settings", size: NSSize(width: 560, height: 400), chrome: false, fits: true) { StartPageSettings().padding(Space.x3).frame(width: 560) },
            // For You: first visit (off, starter routines), then every state of a morning.
            SnapshotScene("for-you-off", size: NSSize(width: 1240, height: 1180), prepare: {
                ProactivityCoordinator.shared.configureForSnapshot(enabled: false, suggestedTemplates: [.morningBrief, .meetingPrep, .calendarRadar, .reminderRadar, .folderWatch])
            }) { ChatView(chat: chat, setup: setup, showingForYou: true) },
            desk("for-you-paused") { paused(Snapshots.sampleMatters()) },
            desk("for-you-paused-empty") { paused([]) },
            SnapshotScene("for-you-paused-routines", size: NSSize(width: 900, height: 860), prepare: { paused([]) }) { ProactiveDeskView(chat: chat, setup: setup, tab: .routines) },
            desk("for-you-morning") { forYou(Snapshots.sampleMatters(), snoozed: Snapshots.sampleSnoozed()) },
            desk("for-you-one") { forYou(Array(Snapshots.sampleMatters().suffix(1))) },
            desk("for-you-empty") { forYou([]) },
            SnapshotScene("tasks", size: NSSize(width: 900, height: 1500), prepare: { forYou([]); Snapshots.showTasks(Snapshots.sampleTasks()) }) { ProactiveDeskView(chat: chat, setup: setup, tab: .tasks) },
            SnapshotScene("tasks-narrow", size: NSSize(width: 460, height: 1500), prepare: { forYou([]); Snapshots.showTasks(Snapshots.sampleTasks()) }) { ProactiveDeskView(chat: chat, setup: setup, tab: .tasks) },
            SnapshotScene("tasks-empty", size: NSSize(width: 900, height: 500), prepare: { forYou([]); Snapshots.showTasks([]) }) { ProactiveDeskView(chat: chat, setup: setup, tab: .tasks) },
            desk("for-you-many", height: 1180) { forYou(Snapshots.manyMatters()) },
            desk("for-you-failed") {
                var routines = Snapshots.sampleRoutines()
                routines[0].lastOutcome = .failed
                forYou([], routines: routines, couldNotRead: true)
            },
            desk("for-you-narrow", width: 640) { forYou(Snapshots.manyMatters()) },
            desk("for-you-wide", width: 1800, height: 1000) { forYou(Snapshots.sampleMatters(), snoozed: Snapshots.sampleSnoozed()) },
            SnapshotScene("routine-editor", size: NSSize(width: 540, height: 640), chrome: false) {
                RoutineEditorSheet(seed: .fromText("Every weekday at 8:30 check my unread invoices"), onDismiss: {})
            },
        ]
    }
}

@MainActor
extension Snapshots {
    /// Thursday, 24 December 2026, made up. `minute`: of the day.
    static func sampleDay(minute: Int = 9 * 60 + 30, matters: [ProactiveMatter]? = nil, events: [CalendarEvent]? = nil, reminders: [ReminderItem]? = nil,
                          failed: Bool = false, long: Bool = false, invited: Bool = false) -> Day {
        let calendar = Calendar.current, german = RoutineUI.language == "de"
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
        return Day.make(facts, matters: prepared, now: at(minute), calendar: calendar, language: RoutineUI.language)
    }

    static func sampleTasks() -> [TaskOverview] {
        let german = RoutineUI.language == "de", online = TaskAI.online(ShareDestination(key: "sample", label: "OpenAI · GPT-6.1 Terra", provider: "OpenAI"), model: nil, connection: nil)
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

    static func sampleRoutines() -> [ProactiveRoutine] {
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

    static func sampleRoutineRuns() -> [RoutineRunRecord] {
        let now = Date()
        func run(_ title: String, _ outcome: RoutineRunOutcome, _ ago: TimeInterval) -> RoutineRunRecord {
            RoutineRunRecord(routineID: UUID(), routineTitle: title, slotKey: "snapshot", outcome: outcome,
                             startedAt: now.addingTimeInterval(-ago - 2), finishedAt: now.addingTimeInterval(-ago))
        }
        return [run("Calendar Radar", .silent, 25 * 60), run("Morning Brief", .prepared, 2 * 3600), run("Unread invoices", .silent, 26 * 3600)]
    }
}
