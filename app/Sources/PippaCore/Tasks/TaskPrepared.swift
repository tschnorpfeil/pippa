import Foundation

/// What Swift does when a task starts, without any AI. The result stands in For You, for as long as the person wants it.
public enum TaskPrepared: String, Codable, Sendable, CaseIterable {
    /// The day at a glance, tomorrow, the next seven days.
    case morning, evening, week
    /// Letters and bills among the new files of a folder.
    case letters
    /// Says what is new in its source, whatever that is.
    case news
    /// Brings the person's own question (`goal`) back; Pippa answers when they ask her to.
    case question
}

public enum TaskNews {
    /// What a run says about the entries that set it off: a title, and one line each. The prompt behind "Open in Chat" is
    /// fixed text, so nothing that was read becomes an instruction.
    public static func draft(_ task: PippaTask, _ run: TaskRun) -> ProactiveMatterDraft? {
        let entries = (run.entries ?? []).compactMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }
        guard !entries.isEmpty, let source = task.trigger?.source else { return nil }
        let shown = entries.prefix(12).map(line), total = max(run.entryCount ?? 0, entries.count)
        let files = entries.compactMap { $0["path"] as? String }.filter { $0.hasPrefix("/") }.prefix(8)
        var lines = shown.map { "• " + [$0.title, $0.detail].filter { !$0.isEmpty }.joined(separator: " · ") }
        if shown.count == 1, let one = shown.first { lines = one.detail.isEmpty ? [] : [one.detail] }
        if total > shown.count { lines.append(L("… and %lld more", table: "Core", total - shown.count)) }
        let soon = source.minutesBefore != nil
        if soon, let link = entries.lazy.compactMap(MeetingService.joinURL).first { lines.append("• Join: " + link.absoluteString) }
        let kind: ProactiveMatterKind = switch source {
        case .path: .watchedFile
        case .tool(let tool, _) where tool.hasPrefix("calendar") && !soon: .calendarChange
        case .tool(let tool, _) where tool.hasPrefix("reminders"): .reminderDue
        default: .routine
        }
        let summary = lines.joined(separator: "\n")
        return ProactiveMatterDraft(kind: kind, matterKey: (soon ? "meeting-prep:" : "news:") + run.id.uuidString, sourceRef: "task:" + task.id.uuidString,
                                    sourceVersion: TaskStep.digest(summary), title: total == 1 ? shown[0].title : L("%lld new: %@", table: "Core", total, task.title), summary: summary,
                                    preparedPrompt: files.isEmpty ? soon ? L("Help me prepare for my next appointment.", table: "Core") : L("What is new there? Look at it with me.", table: "Core")
                                        : L("Please read the attached files and tell me in short what they are about.", table: "Core"),
                                    preparedFiles: Array(files))
    }

    /// Any reader's entry in words: what it is called, and what else tells it apart.
    private static func line(_ entry: [String: Any]) -> (title: String, detail: String) {
        func text(_ key: String) -> String? { (entry[key] as? String).map { RoutineText.cleanLine($0, fallback: "", limit: 160) }.flatMap { $0.isEmpty ? nil : $0 } }
        let file = text("path").map { ($0 as NSString).lastPathComponent }
        let title = ["title", "subject", "name", "chat"].lazy.compactMap(text).first ?? file ?? text("text") ?? L("New entry", table: "Core")
        let day = text("label") ?? text("date")
        let what = entry["no_longer_there"] != nil ? L("No longer there", table: "Core") : entry["changed"] != nil ? L("Changed", table: "Core") : nil
        let detail = [what, text("from"), day, text("time"), text("due"), text("location"), text("list"), title == text("text") ? nil : text("text")]
        return (title, detail.compactMap { $0 }.filter { $0 != title }.joined(separator: " · "))
    }
}
