import AppKit
import PiRPC
import PippaCore
import SwiftUI

/// The first run: choosing an AI, downloading it, what can go wrong, and the online sheet's steps.
/// Made-up providers; nothing signs in or downloads.
extension SnapshotArea {
    static let setup = SnapshotArea("setup") {
        let chat = ChatModel.shared, setup = SetupModel.shared
        let tooSmall = PiSetupState.failed(PiSetupProblem(message: "This Mac has too little memory to run the AI itself.",
                                                          details: "No local model fits this Mac", canRetry: false))
        // First run: the choice with a draft already typed (it stays), and a Mac that can't run the AI.
        @MainActor func firstRun(_ name: String, _ state: PiSetupState) -> SnapshotScene {
            .chat(name) {
                setup.showForSnapshot(state)
                chat.draft = "Fasse meinen Mietvertrag zusammen"
            }
        }
        @MainActor func sheet(_ name: String, picked: String?, problem: String? = nil) -> SnapshotScene {
            SnapshotScene(name, size: NSSize(width: 560, height: 460), prepare: {
                setup.showForSnapshot(.downloading(progress: 0.42, remaining: 380))
            }) {
                OnlineSetupSheet(settings: .shared, setup: setup, provider: Snapshots.sampleProviders(picked: picked, problem: problem),
                                 picked: picked, loadsOnAppear: false) {}
            }
        }
        return [
            .chat("setup") { setup.showForSnapshot(.downloading(progress: 0.42, remaining: 380)) },
            .chat("setup-failed") { setup.showForSnapshot(tooSmall) },
            .chat("setup-space") { setup.showForSnapshot(.failed(PiSetupProblem(.notEnoughSpace(bytes: 3_400_000_000))), detailsOpen: true) },
            firstRun("first-run-choice", .askDownload(bytes: 5_400_000_000)),
            firstRun("first-run-downloading", .downloading(progress: 0.42, remaining: 380)),
            firstRun("first-run-unsupported", tooSmall),
            // After an update that brought a stronger AI: the composer works, the offer stands below it.
            .chat("setup-stronger") { setup.showForSnapshot(.ready(adoptedFrom: nil), upgrade: .askDownload(bytes: 31_300_000_000)) },
            .chat("setup-stronger-loading") { setup.showForSnapshot(.ready(adoptedFrom: nil), upgrade: .downloading(progress: 0.42, remaining: 2400)) },
            .chat("setup-stronger-space") {
                setup.showForSnapshot(.ready(adoptedFrom: nil), upgrade: .failed(PiSetupProblem(.notEnoughSpace(bytes: 12_000_000_000))))
            },
            sheet("online-setup-choose", picked: nil),
            sheet("online-setup-sign-in", picked: "anthropic"),
            sheet("online-setup-activate", picked: "openai"),
            sheet("online-setup-error", picked: "anthropic", problem: T("The connection didn’t work. Please try again.", table: "Settings")),
        ]
    }
}

@MainActor
private extension Snapshots {
    static func sampleProviders(picked: String?, problem: String?) -> PiProviderSettingsModel {
        let catalog = #"[{"id":"openai","name":"OpenAI","configured":true,"methods":[{"id":"oauth","name":"ChatGPT Plus/Pro"},{"id":"api_key","name":"API key"}],"models":[{"id":"gpt-old","name":"GPT Old"},{"id":"gpt-best","name":"GPT Best"}],"defaultModel":"gpt-best"},{"id":"anthropic","name":"Anthropic","configured":false,"methods":[{"id":"oauth","name":"Claude Pro/Max"},{"id":"api_key","name":"API key"}],"models":[]},{"id":"openrouter","name":"OpenRouter","configured":false,"methods":[{"id":"api_key","name":"API key"}],"models":[]},{"id":"custom","name":"Custom","configured":false,"methods":[],"models":[]}]"#
        let model = PiProviderSettingsModel()
        model.providers = (try? JSONDecoder().decode([PiProvider].self, from: Data(catalog.utf8))) ?? []
        if let picked { model.select(picked) }
        model.problem = problem
        return model
    }
}
