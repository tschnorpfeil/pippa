import AppKit
import PippaCore
import SwiftUI

/// ⌘K, "@" and "/", what goes along with a question, and the conversation list while searching, choosing and undoing.
extension SnapshotArea {
    static let keyboard = SnapshotArea("keyboard") {
        let chat = ChatModel.shared, menu = ComposerMenu.shared, palette = PaletteModel.shared, sidebar = SidebarModel.shared
        @MainActor func show(_ current: String? = "c1") { chat.showSample((Snapshots.sampleConversations() + Snapshots.sampleWeb()).sorted { $0.updated > $1.updated }, current: current, answering: false) }
        @MainActor func searching(_ words: String) { Task { await palette.showForSnapshot(words) } }
        @MainActor func typing(_ text: String, _ states: [MentionSources.Source: MentionSources.State] = Snapshots.sampleSources) {
            menu.sources.showForSnapshot(states)
            Task { await menu.showForSnapshot(text) }
        }
        let many = (0..<400).map { number in
            Conversation(id: "m\(number)", title: "Nebenkosten \(2026 - number % 9), Haus \(number)", updated: Date().addingTimeInterval(-Double(number) * 40_000), messages: [
                ChatMessage(role: .assistant, text: "Die Vorauszahlung für Haus \(number) steigt um 12 € im Monat.")])
        }
        return [
            .chat("palette-recent") { show(); searching("") },
            .chat("palette-results") { show(); searching("einst") },
            .chat("palette-typo") { show(); searching("finnzamt") },
            .chat("palette-many", width: 1800, height: 1000, modes: [.light]) { chat.showSample(many, current: "m3", answering: false); searching("nebenkosten") },
            .chat("palette-nothing") { show(); searching("Wie warm wird es auf Kreta?") },
            .chat("palette-narrow-640", width: 640, height: 460) { show(nil); searching("frist") },
            .chat("mention-empty") { show(); typing("@") },
            .chat("mention-typed") { show(); typing("Was schreibt @haus") },
            // What macOS has not allowed: one line, and behind it the choice.
            .chat("mention-locked") {
                show()
                typing("@", [.events: .locked(denied: false), .reminders: .locked(denied: true), .people: .locked(denied: false), .mail: .ready([Snapshots.sampleMentions[0]]), .tabs: .locked(denied: false)])
            },
            .chat("mention-choice", modes: [.light]) {
                show()
                menu.sources.showForSnapshot([.events: .locked(denied: false), .reminders: .locked(denied: true), .people: .locked(denied: false), .mail: .closed])
                Task { await menu.showForSnapshot("@"); if let line = menu.sections.rows.last { menu.run(line) } }
            },
            .chat("mention-loading", modes: [.light]) { chat.showSample([], current: nil, answering: false); typing("@", [.mail: .loading, .events: .loading]) },
            .chat("mention-online", modes: [.light]) { show(); Snapshots.showRestrictedOnline(); typing("@") },
            .chat("mention-start") { show(nil); typing("@") },
            .chat("slash") { show(); typing("/") },
            .chat("slash-narrow-640", width: 640, height: 460) { show(nil); typing(PippaSkill.prefersGerman ? "/zus" : "/sum") },
            .chat("along", panel: .details) {
                show()
                chat.draft = "Passt das zusammen?"
                chat.along = QuestionContext(mentions: Snapshots.sampleMentions, quotes: ["Einwände gehen innerhalb von vier Wochen nach Zugang, also bis 19. November 2026."],
                                             skill: SkillUse(name: "brief-verstehen", title: "Einfach erklären"))
                chat.attachments = [Snapshots.fixture("Rechnung-Oktober.pdf")]
            },
            .chat("details-facts", height: 1000, panel: .details) {
                var all = Snapshots.sampleConversations()
                let facts = ["Bevorzugt kurze Antworten", "Hausarzt ist Dr. Sommer in der Lindenstraße, Termine am liebsten vormittags", "Wohnt in Köln"]
                all[0].messages[3].facts = facts.prefix(2).map(PersonalMemoryStore.digest)
                all[0].withoutFacts = [PersonalMemoryStore.digest(facts[1])]
                chat.showSample(all, current: "c1", answering: false)
                SavedFacts.shared.showForSnapshot(facts)
                ContextPanel.unfolded = true
            },
            .chat("details-online", height: 1000, panel: .details) {
                show()
                Snapshots.showRestrictedOnline()
                chat.along.quotes = ["Drei Monate zum Monatsende"]
                SavedFacts.shared.showForSnapshot(["Wohnt in Köln"])
                ContextPanel.unfolded = true
            },
            .chat("sent-along", modes: [.light]) {
                chat.showSample([Conversation(id: "s", title: "Passt der Termin?", updated: Date(), messages: [
                    ChatMessage(role: .user, text: "Passt der Termin zu dem, was sie schreibt?", files: ["/Users/me/Downloads/Mietvertrag.pdf"],
                                along: QuestionContext(mentions: Snapshots.sampleMentions, quotes: ["Drei Monate zum Monatsende, § 4 Absatz 2."], skill: SkillUse(name: "termin-aus-mail", title: "Termin aus einer Mail"))),
                    ChatMessage(role: .assistant, text: "Ja, am Donnerstag um 15 Uhr hast du nichts anderes."),
                ])], current: "s", answering: false)
            },
            .chat("long-draft", modes: [.light]) {
                show()
                chat.draft = (1...30).map { "Zeile \($0): Bitte prüf diesen Absatz und sag mir, was fehlt." }.joined(separator: "\n")
            },
            // Opened from a search: the long answer stands at the found place, marked for a moment.
            .chat("passage", modes: [.light]) {
                var all = Snapshots.sampleConversations()
                all[1].messages = (1...12).flatMap { number in
                    [ChatMessage(role: .user, text: "Frage \(number)"),
                     ChatMessage(role: .assistant, text: (1...6).map { "Absatz \($0) der Antwort \(number). Der Bescheid nennt eine Frist und einen Betrag, beide stehen auf der zweiten Seite." }.joined(separator: "\n\n") + (number == 5 ? "\n\nDie Kaution bekommst du nach sechs Monaten zurück." : ""))]
                }
                chat.showSample(all, current: "c1", answering: false)
                sidebar.search = "kaution"
                chat.open(all[1].id, at: 9, words: "kaution")
            },
            .chat("sidebar-search") { show(); sidebar.search = "15. november" },
            .chat("sidebar-nothing", modes: [.light]) { show(); sidebar.search = "Kreta" },
            .chat("sidebar-several") { show(); sidebar.selection = ["c1", "c2", "c4"] },
            .chat("sidebar-undo") { show("c2"); chat.delete(["c1", "c2", "c3"]) },
            .chat("sidebar-not-deleted") { show("c2"); chat.deletionProblem = T("The conversation couldn’t be deleted. Check that this Mac has free space, then try again.", table: "Composer") },
        ]
    }
}

@MainActor
private extension Snapshots {
    static var sampleMentions: [Mention] {
        [Mention(kind: .mail, title: "Nebenkostenabrechnung 2025", detail: "Hausverwaltung Berger · Do., 1. Okt.", open: ["tool": "mcp__pippa__mail_read", "message_id": "nk@berger.example"]),
         Mention(kind: .event, title: "Wohnungsübergabe mit der Hausverwaltung", detail: "Do., 15. Okt., 15:00", open: ["tool": "mcp__pippa__calendar_read"], key: "e1")]
    }

    static var sampleSources: [MentionSources.Source: MentionSources.State] {
        [.events: .ready([Mention(kind: .event, title: "Zahnarzt", detail: "Morgen, 09:30", open: [:], key: "e2"), sampleMentions[1],
                          Mention(kind: .event, title: "Elternabend 4b", detail: "Do., 8. Okt., 19:30", open: [:], key: "e3")]),
         .reminders: .ready([Mention(kind: .reminder, title: "Nebenkosten überweisen", detail: "Morgen", open: [:], key: "r1"),
                             Mention(kind: .reminder, title: "Geschenk für Oma besorgen", detail: "Privat", open: [:], key: "r2")]),
         .mail: .ready([sampleMentions[0], Mention(kind: .mail, title: "Elternabend am Donnerstag", detail: "Testschule Musterstadt · Mo., 5. Okt.", open: ["message_id": "a"])]),
         .tabs: .ready([Mention(kind: .tab, title: "Mietkaution – Beispielseite", detail: "beispiel.example", open: [:], key: "https://beispiel.example/kaution")]),
         .people: .ready([Mention(kind: .person, title: "Hausverwaltung Berger", detail: "info@berger-hv.example", open: ["query": "info@berger-hv.example"])])]
    }

    /// An online AI without Mac access: only typed words go there by themselves.
    static func showRestrictedOnline() {
        let model = PiModelSelection(providerID: "openai", modelID: "gpt-fixture", providerName: "OpenAI")
        SettingsModel.shared.showForSnapshot(InferenceSettings(piModel: model), destination: ShareDestination(model, recipient: "account-a"))
        SetupModel.shared.showForSnapshot(.ready(adoptedFrom: nil))
    }
}
