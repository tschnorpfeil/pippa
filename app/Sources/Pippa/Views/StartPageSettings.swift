import PippaCore
import SwiftUI

/// The start page: whether the day stands on it, and whether Pippa may notice questions that come back.
struct StartPageSettings: View {
    @ObservedObject private var today = TodayModel.shared
    @ObservedObject private var coordinator = ProactivityCoordinator.shared

    var body: some View {
        SettingsSection(title: T("Start page", table: "Today")) {
            SettingsRow(title: T("Show my day", table: "Today"),
                        detail: T("Your next events with time and place, due reminders, new documents and what waits in For You, all with their titles. Anyone who sees your screen can read them. Pippa shows only what macOS already lets her read, and it stays on this Mac.", table: "Today")) {
                Toggle(T("Show my day", table: "Today"), isOn: Binding(
                    get: { today.settings.showsDay(calmNotices: coordinator.settings.enabled) }, set: { today.setShowsDay($0) }))
                    .labelsHidden().toggleStyle(.switch)
            }
            SettingsDivider()
            SettingsRow(title: T("Suggest routines", table: "Today"),
                        detail: T("When you ask the same thing on three days, Pippa offers once to do it regularly. To notice, she keeps a scrambled code of each question with day and time on this Mac for four weeks, never the words. Turning this off deletes that record; only which offers you have seen stays, so none comes twice.", table: "Today")) {
                Toggle(T("Suggest routines", table: "Today"), isOn: Binding(
                    get: { today.settings.learnsRoutines }, set: { today.setLearnsRoutines($0) }))
                    .labelsHidden().toggleStyle(.switch)
            }
        }
    }
}
