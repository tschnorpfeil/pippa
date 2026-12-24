import AppKit
import PippaCore
import SwiftUI

/// The start page and For You.
extension SnapshotArea {
    static let today = SnapshotArea("today") {
        let chat = ChatModel.shared, setup = SetupModel.shared
        return [
            .chat("welcome"),
            // Called from Mail or Safari: the open email or page is the first suggestion.
            .chat("welcome-from-mail") { chat.frontApp = "Mail" },
            .chat("welcome-from-safari") { chat.frontApp = "Safari" },
            .chat("welcome-proactive") {
                ProactivityCoordinator.shared.configureForSnapshot(enabled: true, openMatters: Snapshots.sampleMatters())
            },
            // For You: first visit (calm notices off, starter routines), then a day with prepared items and routines.
            SnapshotScene("for-you-empty", size: NSSize(width: 1240, height: 1180), prepare: {
                ProactivityCoordinator.shared.configureForSnapshot(enabled: false, suggestedTemplates: [.morningBrief, .meetingPrep, .calendarRadar, .reminderRadar, .folderWatch])
            }) { ChatView(chat: chat, setup: setup, showingForYou: true) },
            SnapshotScene("for-you-active", size: NSSize(width: 1240, height: 1180), prepare: {
                ProactivityCoordinator.shared.configureForSnapshot(enabled: true, openMatters: Snapshots.sampleMatters(), snoozedMatters: Snapshots.sampleSnoozed(),
                                                                   routines: Snapshots.sampleRoutines(), recentRuns: Snapshots.sampleRoutineRuns(), deliveredTodayCount: 1,
                                                                   nextScheduledSummary: "Evening Preview · Today 18:00", suggestedTemplates: [.reminderRadar])
            }) { ChatView(chat: chat, setup: setup, showingForYou: true) },
            SnapshotScene("routine-editor", size: NSSize(width: 540, height: 640), chrome: false) {
                RoutineEditorSheet(seed: .fromText("Every weekday at 8:30 check my unread invoices"), onDismiss: {})
            },
        ]
    }
}

@MainActor
private extension Snapshots {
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
                            title: "New in Downloads: Rechnung-Oktober.pdf",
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
