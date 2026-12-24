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
        ]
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
