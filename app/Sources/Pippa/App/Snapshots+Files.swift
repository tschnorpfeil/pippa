import AppKit
import PippaCore

/// Snapshot scenes of the file cards (diff, saved document, search results), with made-up files in the snapshot folder.
extension Snapshots {
    static func fileScenes(_ chat: ChatModel) -> [(String, () -> Void, CGFloat, Bool, Bool)] {
        [("files-diff", { chat.showSample(sampleDiff(), current: "diff", answering: false) }, 760, false, false),
         ("files-saved", { chat.showSample(sampleSaved(), current: "saved", answering: false) }, 760, false, false),
         ("files-search", { chat.showSample(sampleSearch(), current: "search", answering: false) }, 860, false, false)]
    }

    private static func fixture(_ name: String, _ text: String) -> URL {
        let url = (fixtureDirectory ?? FileManager.default.temporaryDirectory).appendingPathComponent(name)
        try? text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private static func conversation(_ id: String, _ question: String, _ answer: ChatMessage) -> [Conversation] {
        [Conversation(id: id, title: question, updated: Date(), messages: [ChatMessage(role: .user, text: question), answer])]
    }

    private static func sampleDiff() -> [Conversation] {
        var lines = ["# Packliste Ostsee", ""] + (1...6).map { "- Sache \($0)" } + ["- Zelt", "- Schlafsack", "- Kocher", "", "## Vorher", "- Müll rausbringen", "- Blumen gießen"]
        let before = lines.joined(separator: "\n") + "\n"
        lines[8] = "- Zelt (mit neuen Heringen)"
        lines.insert("- Regenjacke", at: 11)
        lines.removeLast()
        let after = lines.joined(separator: "\n") + "\n"
        let file = fixture("Packliste.md", after)
        let card = FileChangeCard(run: UUID(), path: file.path, folder: "Dokumente › Urlaub", diff: LineDiff(before: before, after: after))
        var undone = card
        undone.path = fixture("Notiz.txt", "Alt\n").path
        undone.diff = LineDiff(before: "Alt\n", after: "Neu\n")
        undone.undo = "changed"
        var answer = ChatMessage(role: .assistant, text: "Ich habe die Regenjacke ergänzt, beim Zelt die Heringe vermerkt und das Blumengießen gestrichen.")
        answer.cards = [.fileChange(card), .fileChange(undone)]
        answer.duration = 6
        return conversation("diff", "Ergänze die Regenjacke in meiner Packliste.", answer)
    }

    private static func sampleSaved() -> [Conversation] {
        let letter = "Erika Muster\nBeispielweg 3\n50667 Köln\n\n# Kündigung\n\nSehr geehrte Damen und Herren,\n\nhiermit kündige ich den Vertrag zum 31.03.2027."
        let folder = fixtureDirectory ?? FileManager.default.temporaryDirectory
        func saved(_ name: String, _ words: String, pages: Int? = nil, rows: Int? = nil, undo: String? = nil) -> ResultCard {
            let data = (try? DocumentExport.data(markdown: pages == nil ? "| Posten | Betrag |\n|---|---|\n| Strom | 82,10 € |" : letter,
                                                 format: DocumentFormat(fileName: name) ?? .pdf, paper: .a4)) ?? Data()
            let url = folder.appendingPathComponent(name)
            try? data.write(to: url)
            return .savedDocument(SavedDocumentCard(run: UUID(), path: url.path, folder: words, bytes: Int64(data.count), pages: pages, rows: rows, undo: undo))
        }
        var answer = ChatMessage(role: .assistant, text: "Der Brief liegt als PDF in deinen Dokumenten, die Kosten als Tabelle daneben.")
        answer.cards = [saved("Kündigung Stromvertrag.pdf", "Dokumente", pages: 1), saved("Stromkosten 2026.xlsx", "Dokumente › Haushalt", rows: 1),
                        saved("Entwurf.docx", "Dokumente", undo: "removed")]
        answer.duration = 11
        return conversation("saved", "Schreib die Kündigung als PDF und die Kosten als Excel.", answer)
    }

    private static func sampleSearch() -> [Conversation] {
        let files: [(String, String, String)] = [
            ("Zahnarzt Heil- und Kostenplan.txt", "Downloads", "Heil- und Kostenplan vom Zahnarzt Dr. Beispiel. Eigenanteil 412,80 Euro, gültig sechs Monate ab Ausstellung."),
            ("Rechnung Zahnreinigung.txt", "iCloud Drive › Gesundheit", "Rechnung über die professionelle Zahnreinigung beim Zahnarzt am 3. März: 95,00 Euro."),
            ("Versicherung Zähne.txt", "Dokumente › Versicherungen", "Zahnzusatzversicherung: Die Rechnung vom Zahnarzt innerhalb von zwölf Monaten einreichen."),
            ("Notizen.txt", "Dokumente", "Zahnarzt anrufen."), ("Alt 2023.txt", "Dokumente › Archiv", "Zahnarzt 2023"), ("Alt 2022.txt", "Dokumente › Archiv", "Zahnarzt 2022"),
        ]
        let words = FileSearchCard.wordStems("Zahnarzt Rechnung")
        let items = files.map { name, folder, text in
            FileSearchCard.Item(path: fixture(name, text).path, folder: folder, modified: Date(timeIntervalSinceReferenceDate: 800_000_000),
                                passage: FileSearchCard.passage(in: text, words: words))
        }
        var answer = ChatMessage(role: .assistant, text: "Der Kostenplan nennt **412,80 €** Eigenanteil.")
        answer.cards = [.fileSearch(FileSearchCard(words: words, items: items, total: 9))]
        answer.steps = [step("f1", "search_files", ["query": "Zahnarzt Rechnung"])]
        answer.duration = 8
        return conversation("search", "Was kostet mich der Zahnarzt?", answer)
    }
}
