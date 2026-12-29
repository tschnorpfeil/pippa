import AppKit
import PiRPC
import PippaCore
import SwiftUI

/// The settings pages, the providers, access to this Mac for an online AI, and the review before sharing.
extension SnapshotArea {
    static let settings = SnapshotArea("settings") {
        let chat = ChatModel.shared, setup = SetupModel.shared
        // One picture per page, as tall as the page. Fixed permission states, so the picture doesn't depend on this Mac.
        let permissions = PermissionStatus(sample: [.calendar: .granted, .reminders: .notDetermined, .photos: .denied,
                                                    .contacts: .granted, .notes: .notDetermined,
                                                    .accessibility: .granted, .mail: .unavailable(""),
                                                    .microphone: .notDetermined])
        let pages = SettingsTab.allCases.map { tab in
            SnapshotScene("settings-\(tab.rawValue)", size: NSSize(width: SettingsWindow.width, height: 400), chrome: false, fits: true, prepare: {
                SavedPasswords.shared.showForSnapshot([.init(id: UUID(), fileName: "Gehaltsabrechnung-Oktober.pdf"),
                                                       .init(id: UUID(), fileName: "Kontoauszug-November.pdf")])
                IslandSelection.shared.showForSnapshot([.init(bundleID: "org.example.writer", team: "A", name: "Example Writer", reads: true),
                                                        .init(bundleID: "org.example.notes", team: "A", name: "Example Notes", reads: false)])
            }) { SettingsView(tab: tab, settings: .shared, setup: setup, permissions: permissions) }
        }
        // A model switch leaves the earlier grant behind. Only fixture recipients, even on a signed-in Mac.
        let access = ["online", "mac"].flatMap { name in
            [
                SnapshotScene("settings-ai-\(name)", size: NSSize(width: SettingsWindow.width, height: 400), chrome: false, fits: true, prepare: {
                    Snapshots.useSampleOnlineAI(macAccess: name == "mac")
                }) { SettingsView(tab: .ai, settings: .shared, setup: setup) },
                .chat("welcome-\(name)", width: 1080, height: 740) { Snapshots.useSampleOnlineAI(macAccess: name == "mac") },
            ]
        }
        // The whole window: the list of pages beside a page, as new and as small as it gets.
        @MainActor func window(_ name: String, _ tab: SettingsTab, _ size: NSSize = SettingsWindow.size, prepare: @escaping @MainActor () -> Void = {}) -> SnapshotScene {
            SnapshotScene(name, size: size, prepare: prepare) {
                SettingsShellView(navigation: SettingsNavigation(showing: tab), settings: .shared, setup: setup, permissions: permissions)
            }
        }
        return pages + access + [
            window("settings-window", .ai),
            window("settings-window-permissions", .permissions),
            window("settings-window-small", .permissions, SettingsWindow.minSize),
            SnapshotScene("settings-forYou-on", size: NSSize(width: SettingsWindow.width, height: 400), chrome: false, fits: true, prepare: {
                ProactivityCoordinator.shared.configureForSnapshot(enabled: true)
            }) { ForYouSettings(showsDetails: true).tint(Theme.accent).frame(width: SettingsWindow.width) },
            SnapshotScene("providers", size: NSSize(width: SettingsWindow.width, height: 820)) {
                SettingsView(tab: .ai, settings: .shared, setup: setup)
            },
            SnapshotScene("providers-first-run", size: NSSize(width: SettingsWindow.width, height: 820), modes: [.light], prepare: {
                setup.showForSnapshot(.askDownload(bytes: 5_400_000_000))
            }) { SettingsView(tab: .ai, settings: .shared, setup: setup) },
            SnapshotScene("settings-ai-local-server", size: NSSize(width: SettingsWindow.width, height: 400), chrome: false, fits: true, prepare: {
                setup.showForSnapshot(.askDownload(bytes: 31_300_000_000))
                let ollama = LocalServerConnection(endpoint: URL(string: "http://127.0.0.1:11434/v1")!, modelID: "gemma4:26b", serverName: "Ollama")
                if let saved = try? InferenceSettings().usingLocalServer(ollama) {
                    SettingsModel.shared.showForSnapshot(saved)
                }
            }) { SettingsView(tab: .ai, settings: .shared, setup: setup) },
            SnapshotScene("local-server-sheet", size: NSSize(width: 520, height: 400), chrome: false, fits: true, prepare: {
                setup.showForSnapshot(.askDownload(bytes: 31_300_000_000))
            }) {
                LocalServerSheet(settings: .shared, setup: setup, detected: Snapshots.sampleLocalServers(), loadsOnAppear: false) {}
            },
            SnapshotScene("provider-login", size: NSSize(width: 520, height: 400), modes: [.light]) {
                ProviderLoginSheet(provider: Snapshots.sampleLogin())
            },
            // The review before sharing (issue #193): made-up texts, Photos set to "Only on this Mac".
            SnapshotScene("share-review", size: NSSize(width: 640, height: 720), prepare: { chat.review = Snapshots.sampleReview() }) {
                ShareReviewSheet(chat: chat)
            },
        ]
    }
}

@MainActor
private extension Snapshots {
    static func useSampleOnlineAI(macAccess: Bool) {
        let model = PiModelSelection(providerID: "anthropic", modelID: "claude-sonnet-5-5", providerName: "Anthropic", modelName: "Claude Sonnet 5.5")
        let current = ShareDestination(model, recipient: "snapshot-account")
        let previous = ShareDestination(key: "pi|fixture|other", label: "Previous", provider: "Fixture", recipient: "snapshot-previous")
        SettingsModel.shared.showForSnapshot(InferenceSettings(piModel: model, macAccess: macAccess ? current : previous), destination: current)
    }

    static func sampleLocalServers() -> [LocalServerClient.DetectedServer] {
        [
            LocalServerClient.DetectedServer(
                preset: .lmStudio,
                endpoint: URL(string: "http://127.0.0.1:1234/v1")!,
                models: [
                    .init(id: "qwen/qwen3-32b", name: "Qwen 3 32B", contextWindow: 32768),
                    .init(id: "gemma-4-26b-it", name: "Gemma 4 26B", contextWindow: 65536),
                ]
            ),
            LocalServerClient.DetectedServer(
                preset: .ollama,
                endpoint: URL(string: "http://127.0.0.1:11434/v1")!,
                models: [
                    .init(id: "gemma4:26b", name: "gemma4:26b", contextWindow: 32768),
                ]
            ),
        ]
    }

    static func sampleLogin() -> PiProviderSettingsModel {
        let preview = PiProviderSettingsModel()
        preview.providers = (try? JSONDecoder().decode([PiProvider].self, from: Data(#"[{"id":"openrouter","name":"OpenRouter","configured":false,"methods":[],"models":[]}]"#.utf8))) ?? []
        preview.selectedID = "openrouter"
        preview.prompt = try? JSONDecoder().decode(PiProviderEvent.self, from: Data(#"{"event":"prompt","id":"key","type":"secret","message":"API key","placeholder":"Enter API key"}"#.utf8))
        return preview
    }

    static func sampleReview() -> ShareReview {
        var rules = SourceSharing(); rules.photos = .localOnly
        let destination = ShareDestination(PiModelSelection(providerID: "openai", modelID: "gpt-best", providerName: "OpenAI", modelName: "GPT Best"), recipient: "snapshot-account")
        let plan = SharePlan(destination: destination, question: "Is the notice period in my lease right?", candidates: [
            SharePiece(sources: [.documents], title: "Lease (sample).pdf", text: "§ 4 Notice period\nEither party may end the lease with three months’ notice to the end of a month."),
            SharePiece(sources: [.mail, .calendar], title: T("Pippa’s answer on this Mac", table: "App"),
                       text: "The landlord’s email asks you to confirm by 30 November. Your calendar has nothing that day."),
            SharePiece(sources: [.photos], title: "Picture “Scan 12.jpg”", text: "unused"),
        ], rules: rules)
        return ShareReview(plan: plan, handoff: false, files: [])
    }
}
