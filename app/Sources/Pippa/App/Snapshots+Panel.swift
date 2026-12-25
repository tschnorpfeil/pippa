import AppKit
import PippaCore
import SwiftUI

/// The side panel in each of its tabs, wide and in a window without room for the conversation list beside it.
extension SnapshotArea {
    static let panel = SnapshotArea("panel") {
        let chat = ChatModel.shared
        return [
            // More conversations than fit: the bar under the list has to stay readable.
            .chat("list-long", panel: nil) {
                let sample = Snapshots.sampleConversations()
                chat.showSample(sample + (1...40).map { Conversation(id: "old\($0)", title: "Kündigungsfrist \($0)", updated: Date(timeIntervalSinceNow: -86400 * Double(8 + $0)), messages: [ChatMessage(role: .user, text: "Bis wann?")]) }, current: "c1", answering: false)
            },
            .chat("context", panel: .details) { chat.showSample(Snapshots.sampleConversations(), current: "c1", answering: false) },
            // A document too long to read at once: "About this answer" lists Pippa's notes on it.
            .chat("context-notes", panel: .details) { chat.showSample(Snapshots.sampleLongDocument() + Snapshots.sampleConversations(), current: "thesis", answering: false) },
            .chat("panel-artifact", panel: .artifact("a1")) {
                chat.showSample(Snapshots.sampleConversations(), current: "c1", answering: false)
                ArtifactRegistry.shared.register(PanelArtifact(id: "a1", title: "Nebenkosten pro Jahr", symbol: "chart.bar", conversation: "c1"))
            },
            .chat("panel-browser", panel: .browser) { chat.showSample(Snapshots.sampleWeb() + Snapshots.sampleConversations(), current: "web", answering: false) },
            // Pippa waits for a sign-in: the panel opened by itself on the browser.
            .chat("panel-handoff") {
                chat.showSample(Snapshots.sampleConversations(answering: true), current: "c1", answering: true)
                WKBrowserSession.shared.showHandoff("Bitte melde dich hier an. Pippa sieht dein Passwort nie.", conversation: "c1")
            },
            .chat("panel-compact", width: 1000, panel: .details) { chat.showSample(Snapshots.sampleConversations(), current: "c1", answering: false) },
            // The lowest window there is: Details scrolls, the composer stays whole.
            .chat("panel-short", width: 640, height: 460, panel: .details) { chat.showSample(Snapshots.sampleConversations(), current: "c1", answering: false) },
            // All three tabs and the button's count above the narrowest panel.
            .chat("panel-smallest", width: 640, panel: .browser) {
                chat.showSample(Snapshots.sampleConversations(), current: "c1", answering: false)
                ArtifactRegistry.shared.register(PanelArtifact(id: "a1", title: "Nebenkosten pro Jahr", symbol: "chart.bar", conversation: "c1"))
            },
        ]
    }
}

@MainActor
private extension Snapshots {
    static func sampleLongDocument() -> [Conversation] {
        var answer = ChatMessage(role: .assistant, text: """
        Die Arbeit untersucht, wie sich **Wärmepumpen in Altbauten** rechnen.

        - **Methode:** 42 Gebäude, Messzeitraum zwei Heizperioden
        - **Ergebnis:** Jahresarbeitszahl im Mittel 3,4; unter 2,8 nur ohne Dämmung der obersten Geschossdecke
        - **Fazit:** wirtschaftlich ab einer Vorlauftemperatur unter 55 °C

        Ich habe das Dokument in Teilen gelesen und mir Notizen gemacht. Für ein genaues Zitat lese ich die Stelle nach.
        """)
        answer.steps = [step("t1", "read", ["path": "/Users/me/Documents/Thesis.docx"], seconds: 312)]
        answer.duration = 341
        answer.sources = [ChatSource(kind: .file, name: "Thesis.docx", location: "/Users/me/Documents/Thesis.docx", detail: nil,
                                     notes: "/Users/me/Library/Application Support/Pippa/digests/Thesis.docx.3f9a1c2b7d.md")]
        answer.context = ContextUsage(tokens: 9_870, window: 16_384)
        answer.session = PiSession.macSession
        return [Conversation(id: "thesis", title: "Thesis zusammenfassen", updated: Date(), messages: [
            ChatMessage(role: .user, text: "Fass mir die Thesis zusammen.", files: ["/Users/me/Documents/Thesis.docx"]), answer,
        ])]
    }
}
