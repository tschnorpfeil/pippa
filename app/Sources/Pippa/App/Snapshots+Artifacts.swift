import AppKit
import PippaCore
import SwiftUI

/// Pictures inside an answer. Drawings and HTML need `PIPPA_SNAPSHOT_LIVE=1`: the window server draws web views.
extension SnapshotArea {
    static let artifacts = SnapshotArea("artifacts") {
        let chat = ChatModel.shared
        return [
            .chat("artifacts-charts", height: 3000) { chat.showSample(Snapshots.sampleCharts(island: false), current: "charts", answering: false) },
            .chat("artifacts-pages", height: 1300) { chat.showSample(Snapshots.samplePages(), current: "pages", answering: false) },
            .chat("artifacts-writing") { chat.showSample(Snapshots.sampleDrawing(), current: "drawing", answering: true, writing: true) },
            .chat("artifacts-table", height: 1100) {
                chat.showSample(Snapshots.sampleTables(), current: "tables", answering: false)
                Snapshots.sort("tables", column: 2, ascending: false)
            },
            // A sum with the rows that are in it, and a table whose arithmetic leaves a doubt.
            .chat("artifacts-table-sum", height: 900) {
                let bill = "Die Rechnung im Überblick:\n\n| Posten | Betrag |\n|---|---:|\n| Transport | 1.240,00 € |\n| Kartons | 80,50 € |\n| Netto | 1.320,50 € |\n| MwSt. 19 % | 250,90 € |\n| **Gesamt** | **1.571,40 €** |"
                chat.showSample([Conversation(id: "tables", title: "Rechnung", updated: Date(), messages: [ChatMessage(role: .user, text: "Was kostet der Umzug?"), ChatMessage(role: .assistant, text: bill)])],
                                current: "tables", answering: false)
                Snapshots.version("tables", 1, 1).map(ArtifactLibrary.shared.table)?.column = 1
            },
            .chat("artifacts-table-total", height: 900) {
                let bill = "Die Rechnung im Überblick:\n\n| Posten | Betrag |\n|---|---:|\n| Transport | 1.240,00 € |\n| Kartons | 80,50 € |\n| Gesamtkosten netto | 1.320,50 € |\n| Trinkgeld | 40,00 € |"
                chat.showSample([Conversation(id: "tables", title: "Rechnung", updated: Date(), messages: [ChatMessage(role: .user, text: "Was kostet der Umzug?"), ChatMessage(role: .assistant, text: bill)])],
                                current: "tables", answering: false)
                Snapshots.version("tables", 1, 1).map(ArtifactLibrary.shared.table)?.column = 1
            },
            .chat("artifacts-table-narrow", width: 640, height: 1100) { chat.showSample(Snapshots.sampleTables(), current: "tables", answering: false) },
            .chat("artifacts-table-wide", width: 1800, height: 1100) { chat.showSample(Snapshots.sampleTables(), current: "tables", answering: false) },
            .chat("artifacts-table-writing") {
                var sample = Snapshots.sampleTables()
                sample[0].messages[1].text = String(sample[0].messages[1].text.prefix(330))
                chat.showSample(sample, current: "tables", answering: true, writing: true)
            },
            .chat("artifacts-checklist") { chat.showSample(Snapshots.sampleChecklist(), current: "list", answering: false) },
            .chat("artifacts-draft", height: 900) { chat.showSample(Snapshots.sampleDrafts(), current: "drafts", answering: false) },
            .chat("artifacts-draft-narrow", width: 640, height: 900) {
                var sample = Snapshots.sampleDrafts()
                sample[0].messages[1].text = sample[0].messages[1].text.replacingOccurrences(of: "anna.weber@example.org", with: "anna.weber-hausverwaltung.nordstadt@example.org")
                sample[0].messages[1].drafts = nil
                chat.showSample(sample, current: "drafts", answering: false)
            },
            .chat("artifacts-panel-chart") {
                chat.showSample(Snapshots.sampleVersions(), current: "versions", answering: false)
                Snapshots.open("versions", answer: 3, block: 1)
            },
            .chat("artifacts-panel-chart-small", width: 640) {
                chat.showSample(Snapshots.sampleVersions(), current: "versions", answering: false)
                Snapshots.open("versions", answer: 1, block: 1)
            },
            // The least window with room for both.
            .chat("artifacts-panel-chart-740", width: 740) {
                chat.showSample(Snapshots.sampleVersions(), current: "versions", answering: false)
                Snapshots.open("versions", answer: 3, block: 1)
            },
            .chat("artifacts-panel-drawing") {
                chat.showSample(Snapshots.samplePages(), current: "pages", answering: false)
                Snapshots.open("pages", answer: 1, block: 1)
            },
            .chat("artifacts-panel-table", width: 1800, height: 900) {
                chat.showSample(Snapshots.sampleTables(), current: "tables", answering: false)
                Snapshots.sort("tables", column: 2, ascending: true)
                Snapshots.open("tables", answer: 1, block: 1)
            },
            .chat("artifacts-panel-table-small", width: 640) {
                chat.showSample(Snapshots.sampleTables(), current: "tables", answering: false)
                Snapshots.open("tables", answer: 1, block: 3)
            },
            .chat("artifacts-panel-draft") {
                chat.showSample(Snapshots.sampleDrafts(), current: "drafts", answering: false)
                Snapshots.open("drafts", answer: 1, block: 1)
            },
            // A long table still being written: its rows go on in the answer, not in the panel.
            .chat("artifacts-table-writing-long", height: 1100) { chat.showSample(Snapshots.sampleLongTable(), current: "tables", answering: true, writing: true) },
            .chat("artifacts-table-writing-narrow", width: 640) { chat.showSample(Snapshots.sampleLongTable(), current: "tables", answering: true, writing: true) },
        ]
    }
}

@MainActor
private extension Snapshots {
    static func version(_ conversation: String, _ answer: Int, _ block: Int) -> ArtifactLibrary.Version? {
        ChatModel.shared.conversations.first { $0.id == conversation }.map { .init(message: $0.messages[answer].id, block: block) }
    }

    /// A click on Enlarge.
    static func open(_ conversation: String, answer: Int, block: Int) {
        if let version = version(conversation, answer, block) { ArtifactLibrary.shared.open(version, in: .shared) }
    }

    static func sort(_ conversation: String, column: Int, ascending: Bool) {
        guard let state = version(conversation, 1, 1).map(ArtifactLibrary.shared.table) else { return }
        state.sort = .init(column: column, ascending: ascending)
        state.column = column
    }

    static func sampleLongTable() -> [Conversation] {
        let rows = (1...40).map { "| Posten \($0) | \(12 + ($0 * 7) % 30) Stück | \(41 + ($0 * 13) % 30),\(10 + ($0 * 7) % 89) € |" }
        return [Conversation(id: "tables", title: "Inventar", updated: Date(), messages: [
            ChatMessage(role: .user, text: "Mach mir eine Liste vom Lager."),
            ChatMessage(role: .assistant, text: "Das liegt im Lager:\n\n| Posten | Menge | Wert |\n|---|---:|---:|\n" + rows.joined(separator: "\n")),
        ])]
    }

    static func sampleTables() -> [Conversation] {
        let months = ["Januar", "Februar", "März", "April", "Mai", "Juni", "Juli", "August", "September", "Oktober", "November", "Dezember"]
        let rows = (0..<36).map { "| \(months[$0 % 12]) \(2024 + $0 / 12) | \(180 + ($0 * 37) % 90) kWh | \(41 + ($0 * 13) % 30),\(10 + ($0 * 7) % 89) € |" }
        return [Conversation(id: "tables", title: "Angebote vergleichen", updated: Date(), messages: [
            ChatMessage(role: .user, text: "Vergleich mir die Angebote der Umzugsfirmen."),
            ChatMessage(role: .assistant, text: """
            Das sind die Angebote, alle mit **Halteverbot** und Montage:

            | Firma | Termin | Preis | Bewertung | Anmerkung |
            |---|---|---:|---|---|
            | **Müller Umzüge** | 14.11.2026 | 1.240,00 € | 4,7 | Kisten inklusive |
            | Blitz Transporte | 7.11.2026 | 980,50 € | 3,9 | Kisten kosten 2,50 € je Stück, Rückgabe innerhalb von vier Wochen |
            | Umzug Nord | 21.11.2026 | 1.410,00 € | 4,8 | |
            | Heimwärts | 2.12.2026 | 1.105,00 € | 4,2 | `HEIM10` spart zehn Prozent |
            | Summe | | 4.735,50 € | | |

            Zum Vergleich der Verbrauch der letzten Jahre:

            | Monat | Verbrauch | Kosten |
            |---|---:|---:|
            \(rows.joined(separator: "\n"))

            Und wer wann hilft:

            | Name | Montag | Dienstag | Mittwoch | Donnerstag | Freitag | Samstagvormittag | Samstagnachmittag | Telefonnummer | Ansprechpartner |
            |---|---|---|---|---|---|---|---|---|---|
            | Jana | ja | nein | ja | nein | ja | Kartons packen | Lampen abnehmen | 0170 1234567 | Hausverwaltung |
            | Theo | nein | ja | ja | nein | nein | Transporter holen | Schlüsselübergabe | 0171 7654321 | Autovermietung |
            """),
        ])]
    }

    static func sampleChecklist() -> [Conversation] {
        var answer = ChatMessage(role: .assistant, text: """
        Das ist noch zu tun:

        - [x] Mietvertrag kündigen
        - [x] Umzugsfirma beauftragen
        - [ ] **Nachsendeauftrag** bei der Post stellen
        - [ ] Zählerstände ablesen und an die Stadtwerke melden, am besten mit Foto, damit es später keine Rückfragen gibt
          - [ ] Strom
          - [ ] Gas
        - [ ] Schlüssel übergeben

        Und das hast du schon beisammen:

        1. Übergabeprotokoll
        2. Kautionsbeleg
        """)
        answer.receipts = [PippaMCPWriteReceipt(action: "reminderAdd", outcome: "done", name: "Nachsendeauftrag bei der Post stellen",
                                                created: CreatedItem(integration: .reminders, identifier: "sample", modified: Date(), fingerprint: "sample"))]
        return [Conversation(id: "list", title: "Umzug vorbereiten", updated: Date(), messages: [
            ChatMessage(role: .user, text: "Was muss ich vor dem Umzug noch erledigen?"), answer,
        ])]
    }

    static func sampleDrafts() -> [Conversation] {
        var answer = ChatMessage(role: .assistant, text: """
        Hier ist der Entwurf:

        ```draft
        An: Anna Weber <anna.weber@example.org>
        Betreff: Übergabe der Wohnung

        Guten Tag Frau Weber,

        passt Ihnen die Übergabe am 30. November um 10:00 Uhr? Ich bringe alle Schlüssel und das Protokoll mit.

        Viele Grüße
        Alex Beispiel
        ```

        Und kürzer als Nachricht für die Nachbarn:

        ```draft
        Hallo zusammen, wir ziehen am 28. November aus. Es kann ab 8 Uhr etwas laut werden, bitte entschuldigt das!
        ```
        """)
        if case .artifact(let draft) = MarkdownBlock.parse(answer.text)[1] {
            var edit = DraftEdit(block: 1, source: draft.source)
            edit.body = edit.body.replacingOccurrences(of: "um 10:00 Uhr", with: "um 11:30 Uhr")
            answer.text = MarkdownBlock.replaceDraft(1, with: edit.written, in: answer.text)?.text ?? answer.text
            answer.drafts = [edit]
        }
        return [Conversation(id: "drafts", title: "Mail an die Vermieterin", updated: Date(), messages: [
            ChatMessage(role: .user, text: "Schreib der Vermieterin wegen der Übergabe."), answer,
        ])]
    }

    /// The same chart twice, with one month more the second time.
    static func sampleVersions() -> [Conversation] {
        func chart(_ labels: String, _ first: String, _ second: String) -> String {
            """
            Deine Ausgaben im Vergleich:

            ```chart
            {"type":"bar","title":"Ausgaben pro Monat","unit":"€","labels":[\(labels)],"series":[{"name":"Lebensmittel","values":[\(first)]},{"name":"Freizeit","values":[\(second)]}]}
            ```

            | Monat | Summe |
            |---|---:|
            | Juli | 512,40 € |
            """
        }
        return [Conversation(id: "versions", title: "Ausgaben", updated: Date(), messages: [
            ChatMessage(role: .user, text: "Zeig mir meine Ausgaben."),
            ChatMessage(role: .assistant, text: chart(#""Juli","August","September""#, "312,340,298", "200,185,240")),
            ChatMessage(role: .user, text: "Nimm den Oktober dazu."),
            ChatMessage(role: .assistant, text: chart(#""Juli","August","September","Oktober""#, "312,340,298,355", "200,185,240,120")),
        ])]
    }
}

@MainActor
private extension Snapshots {
    /// The drawing is an unedited answer of the local Qwen 4.
    static func samplePages() -> [Conversation] {
        [Conversation(id: "pages", title: "Ablaufplan", updated: Date(), messages: [
            ChatMessage(role: .user, text: "Zeig mir den Ablauf und eine Übersicht."),
            ChatMessage(role: .assistant, text: """
            So läuft der Umzug ab:

            ```svg
            <svg viewBox="0 0 720 220" xmlns="http://www.w3.org/2000/svg" font-family="sans-serif">
              <defs>
                <marker id="pfeil" markerWidth="10" markerHeight="10" refX="8" refY="3" orient="auto">
                  <path d="M0,0 L8,3 L0,6 Z" fill="#555"/>
                </marker>
              </defs>
              <rect x="20" y="60" width="190" height="90" rx="12" fill="#e8f0fe" stroke="#4285f4" stroke-width="2"/>
              <text x="115" y="95" text-anchor="middle" font-size="15" font-weight="bold" fill="#1a3d7c">1. Wohnung kündigen</text>
              <text x="115" y="118" text-anchor="middle" font-size="13" fill="#333">Frist beachten,</text>
              <text x="115" y="136" text-anchor="middle" font-size="13" fill="#333">Kündigung bestätigen lassen</text>
              <line x1="210" y1="105" x2="255" y2="105" stroke="#555" stroke-width="2" marker-end="url(#pfeil)"/>
              <rect x="260" y="60" width="190" height="90" rx="12" fill="#fef3e0" stroke="#f4a242" stroke-width="2"/>
              <text x="355" y="95" text-anchor="middle" font-size="15" font-weight="bold" fill="#8a5a12">2. Kartons packen</text>
              <text x="355" y="118" text-anchor="middle" font-size="13" fill="#333">Karton für Karton,</text>
              <text x="355" y="136" text-anchor="middle" font-size="13" fill="#333">mit Beschriftung + Helfer planen</text>
              <line x1="450" y1="105" x2="495" y2="105" stroke="#555" stroke-width="2" marker-end="url(#pfeil)"/>
              <rect x="500" y="60" width="190" height="90" rx="12" fill="#e6f4ea" stroke="#34a853" stroke-width="2"/>
              <text x="595" y="95" text-anchor="middle" font-size="15" font-weight="bold" fill="#1e6b34">3. Übergabe</text>
              <text x="595" y="118" text-anchor="middle" font-size="13" fill="#333">Wohnung besichtigt übergeben,</text>
              <text x="595" y="136" text-anchor="middle" font-size="13" fill="#333">Protokoll + Schlüssel zurück</text>
            </svg>
            ```

            Und die Übersicht:

            ```html
            <style>.g{display:grid;grid-template-columns:1fr 1fr 1fr;gap:12px}.g div{background:#f3f4f6;border-radius:10px;padding:14px}b{font-size:22px;display:block}</style>
            <h3 style="margin-top:0">Umzug in Zahlen</h3><div class="g"><div><b>42</b>Kisten</div><div><b>3</b>Helfer</div><div><b>1.240 €</b>Kosten</div></div>
            ```
            """),
        ])]
    }

    /// The block is still being written.
    static func sampleDrawing() -> [Conversation] {
        [Conversation(id: "drawing", title: "Diagramm", updated: Date(), messages: [
            ChatMessage(role: .user, text: "Zeig mir die Kosten als Diagramm."),
            ChatMessage(role: .assistant, text: "Hier sind die Kosten:\n\n```chart\n{\"type\":\"bar\",\"labels\":["),
        ])]
    }
}
