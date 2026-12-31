import Foundation

/// The routines of Pippa 1.8 and older become tasks, once (docs/tasks.md). Their file stays where it is and is only read.
/// They keep what they were allowed: reading, with the AI on this Mac or without one.
public enum TaskMigration {
    private enum Template: String, Decodable { case morningBrief, eveningPreview, weeklyReview, folderWatch, calendarRadar, meetingPrep, reminderRadar, followUp, customCheck }
    private enum Trigger: Decodable {
        case schedule(ProactiveSchedule), folder(path: String, bookmark: Data?), calendarChange(lookaheadHours: Int), upcomingMeeting(leadMinutes: Int), reminderDue
    }
    private struct Routine: Decodable {
        var id: UUID, title: String, instruction: String, template: Template, trigger: Trigger, enabled: Bool
        var executionMode: String?, deliveryMode: String?, builtInKey: String?, lastRunAt: Date?
    }
    private struct OldSettings: Decodable {
        struct Proactivity: Decodable {
            var enabled: Bool?, morningBriefEnabled: Bool?, morningBriefHour: Int?, morningBriefMinute: Int?, watchedFolderPath: String?, watchedFolderBookmark: Data?
        }
        var proactivity: Proactivity?
    }

    /// What was set up, as tasks, and which of them were switched off. Throws when it cannot be read: tried again next time.
    /// `language`: for the titles of the routines that came with Pippa.
    static func read(_ directory: URL, language: String) throws -> [(task: PippaTask, paused: Bool)] {
        let about = directory.appendingPathComponent("settings.json")
        // A file that says nothing any more leaves the routines paused, so none starts that was switched off.
        let saved = FileManager.default.fileExists(atPath: about.path) ? try Data(contentsOf: about) : Data()
        let settings = (try? JSONDecoder().decode(OldSettings.self, from: saved))?.proactivity
        let file = directory.appendingPathComponent("Proactivity/routines.sqlite")
        guard FileManager.default.fileExists(atPath: file.path) else {
            // Switched on, but never started since: only the morning overview was on from the beginning.
            guard settings?.enabled == true else { return [] }
            let de = RoutineText.isGerman(language)
            var tasks: [(PippaTask, Bool)] = []
            if settings?.morningBriefEnabled != false {
                tasks.append((PippaTask(title: de ? "Morgenbrief" : "Morning Brief", goal: "", mayChange: false, ai: .thisMac, prepares: .morning,
                                        trigger: TaskTrigger(source: .time(ProactiveSchedule.daily(hour: settings?.morningBriefHour ?? 8, minute: settings?.morningBriefMinute ?? 0).normalized), repeats: true)), false))
            }
            if let path = folder(settings?.watchedFolderPath ?? "", settings?.watchedFolderBookmark) {
                tasks.append((PippaTask(title: de ? "Ordner beobachten" : "Watch Folder", goal: "", mayChange: false, ai: .thisMac, prepares: .letters, trigger: TaskTrigger(source: .path(path), repeats: true)), false))
            }
            return tasks
        }
        let rows = try SQLiteDB(path: file.path).query("SELECT record_json FROM routines ORDER BY rowid")
        return rows.compactMap { row in
            // One that cannot be read does not keep the others back.
            guard let text = row.first?.string, let routine = try? JSONDecoder().decode(Routine.self, from: Data(text.utf8)), let task = task(routine) else { return nil }
            // The ones that came with Pippa and were never used are not the person's.
            guard routine.enabled || routine.builtInKey == nil || routine.lastRunAt != nil else { return nil }
            return (task, !routine.enabled || settings?.enabled != true)
        }
    }

    private static func task(_ routine: Routine) -> PippaTask? {
        let source: TaskTrigger.Source
        switch routine.trigger {
        case .schedule(let schedule):
            if case .once(let date) = schedule, date <= Date() { return nil }
            source = .time(schedule.normalized)
        case .folder(let path, let bookmark):
            guard let path = folder(path, bookmark) else { return nil }
            source = .path(path)
        case .calendarChange(let hours): source = .tool("calendar_read", arguments: TaskStep.canonical(["period": "next_days", "days": min(max((hours + 23) / 24 + 1, 1), CalendarRange.maxDays)]))
        case .upcomingMeeting(let minutes): source = .before(minutes: minutes)
        case .reminderDue: source = .tool("reminders_read", arguments: TaskStep.canonical(["days": 1]))
        }
        var goal = "", prepares: TaskPrepared?
        switch routine.template {
        case .morningBrief: prepares = .morning
        case .eveningPreview: prepares = .evening
        case .weeklyReview: prepares = .week
        case .folderWatch: prepares = .letters
        case .calendarRadar, .meetingPrep, .reminderRadar: prepares = .news
        case .followUp, .customCheck:
            goal = routine.instruction
            prepares = routine.executionMode == "localAIReadOnly" ? nil : .question
        }
        let changes = if case .calendarChange = routine.trigger { true } else { false }
        var task = PippaTask(id: routine.id, title: routine.title, goal: goal, mayChange: false, ai: .thisMac, prepares: prepares, trigger: TaskTrigger(source: source, changes: changes, repeats: true))
        if routine.deliveryMode == "deskOnly" { task.isSilent = true }
        return task.isComplete ? task : nil
    }

    /// Where the folder is now, also when it was renamed.
    private static func folder(_ path: String, _ bookmark: Data?) -> String? {
        var stale = false
        if let bookmark, let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale) { return url.path }
        return path.isEmpty ? nil : path
    }
}

extension TaskStore {
    /// Takes over the old routines, once: the tasks and the note that it happened are one transaction.
    @discardableResult
    public func takeOverRoutines(from directory: URL, language: String, now: Date = Date()) throws -> Int {
        guard try !hasTakenOverRoutines() else { return 0 }
        let old = try TaskMigration.read(directory, language: language)
        try transaction {
            for (task, paused) in old {
                // One that does not fit does not keep the others back.
                do { try add(task, request: "routine:" + task.id.uuidString, now: now) } catch TaskStoreError.invalidRequest { continue }
                if paused { try pause(task.id, true, now: now) }
            }
            try noteTakenOverRoutines()
        }
        return old.count
    }
}
