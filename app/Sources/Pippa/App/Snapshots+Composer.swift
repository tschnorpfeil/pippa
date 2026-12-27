import AppKit
import PippaCore
import SwiftUI

/// The question field with files, also in narrow windows.
extension SnapshotArea {
    static let composer = SnapshotArea("composer") {
        let chat = ChatModel.shared, files = [Snapshots.fixture("Rechnung-Oktober.pdf"), Snapshots.fixture("IMG-2041.png")]
        let model = PiModelSelection(providerID: "openai", modelID: "gpt-3", providerName: "OpenAI", modelName: "GPT-6.1 Terra")
        // The open list behind the AI's name, as it stands in its popover.
        @MainActor func picker(_ name: String, online: Bool, query: String = "", accounts: Bool = true) -> SnapshotScene {
            SnapshotScene(name, size: NSSize(width: 340, height: 480), chrome: false, prepare: {
                if online { SettingsModel.shared.showForSnapshot(InferenceSettings(piModel: model), destination: ShareDestination(model, recipient: "account")) }
                AIPickerModel.shared.showForSnapshot(accounts ? Snapshots.sampleAccounts : [], query: query)
            }) { AIPickerList(picker: .shared).background(Color(nsColor: Theme.chatTint)) }
        }
        return [
            picker("ai-picker", online: true),
            picker("ai-picker-search", online: true, query: "claude"),
            picker("ai-picker-nothing", online: true, query: "zzzz"),
            picker("ai-picker-this-mac", online: false, accounts: false),
            .chat("ai-this-mac", width: 860, height: 520) {},
            .chat("ai-online") {
                chat.showSample(Snapshots.sampleConversations(), current: nil, answering: false)
                SettingsModel.shared.showForSnapshot(InferenceSettings(piModel: model), destination: ShareDestination(model, recipient: "account"))
            },
            .chat("ai-online-narrow-640", width: 640, height: 520, modes: [.light]) {
                SettingsModel.shared.showForSnapshot(InferenceSettings(piModel: model), destination: ShareDestination(model, recipient: "account"))
                chat.draft = "Fasse meinen Mietvertrag zusammen"
            },
            .chat("attachments") {
                chat.showSample(Snapshots.sampleConversations(), current: nil, answering: false)
                chat.attachments = files
            },
            .chat("attachments-narrow-640", width: 640, height: 520, modes: [.light]) { chat.attachments = files },
            .chat("attachments-narrow-860", width: 860, height: 520, modes: [.light]) { chat.attachments = files },
        ]
    }
}

extension Snapshots {
    /// Two signed-in services, one with more models than show at first, and one that is not signed in.
    static var sampleAccounts: [PiProvider] {
        func models(_ names: [String], _ id: String) -> [PiProvider.Model] { names.enumerated().map { .init(id: "\(id)-\($0)", name: $1) } }
        return [
            PiProvider(id: "anthropic", name: "Anthropic", configured: true, methods: [],
                       models: models(["Claude Haiku 5.5", "Claude Opus 5.6", "Claude Sonnet 5.6"], "claude"), defaultModel: "claude-1"),
            PiProvider(id: "openai", name: "OpenAI", configured: true, methods: [],
                       models: models(["GPT-6.1", "GPT-6.1 Mini", "GPT-6.1 Nano", "GPT-6.1 Terra", "GPT-6", "GPT-6 Mini", "GPT-5.5", "GPT-5.5 Mini", "GPT-5", "o5"], "gpt"),
                       defaultModel: "gpt-0"),
            PiProvider(id: "openrouter", name: "OpenRouter", configured: false, methods: [], models: []),
        ]
    }
}
