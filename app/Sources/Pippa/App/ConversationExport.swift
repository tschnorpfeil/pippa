import AppKit
import PippaCore
import UniformTypeIdentifiers

/// A conversation as a document: questions, answers, what the cards showed and what was read. Markdown or PDF, only where
/// the person says.
@MainActor
enum ConversationExport {
    enum Format: String { case markdown = "md", pdf }

    /// One conversation: a save panel. Several: a folder, one file each, never over one that is there.
    static func save(_ conversations: [Conversation], as format: Format) {
        let conversations = conversations.filter { !$0.messages.isEmpty }
        guard let first = conversations.first else { return }
        if conversations.count == 1 {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = fileName(first, format)
            panel.allowedContentTypes = [format == .pdf ? .pdf : UTType(filenameExtension: "md") ?? .plainText]
            guard panel.runModal() == .OK, let url = panel.url else { return }
            attempt { try data(first, as: format).write(to: url, options: .atomic); return [url] }
        } else {
            let panel = NSOpenPanel()
            panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.canCreateDirectories = true
            panel.prompt = T("Export Here", table: "Composer")
            guard panel.runModal() == .OK, let folder = panel.url else { return }
            attempt { try write(conversations, as: format, to: folder) }
        }
    }

    static func write(_ conversations: [Conversation], as format: Format, to folder: URL) throws -> [URL] {
        try conversations.map { try DocumentExport.save(data($0, as: format), name: fileName($0, format), in: folder) }
    }

    /// Shows the files in the Finder, or says that it failed.
    private static func attempt(_ work: () throws -> [URL]) {
        do { NSWorkspace.shared.activateFileViewerSelecting(try work()) } catch {
            UserMessage.record(error, context: "gespraech-export")
            let alert = NSAlert()
            alert.messageText = T("Pippa couldn’t save the export.", table: "Composer")
            alert.informativeText = T("Choose another folder and try again.", table: "Composer")
            alert.runModal()
        }
    }

    static func data(_ conversation: Conversation, as format: Format) throws -> Data {
        let text = markdown(conversation)
        return format == .pdf ? try DocumentExport.data(markdown: text, format: .pdf, title: conversation.title) : Data(text.utf8)
    }

    static func fileName(_ conversation: Conversation, _ format: Format) -> String {
        // `fileName` knows only document formats: "pdf" stands in for the check of the name itself.
        let base = DocumentExport.fileName(String(conversation.title.prefix(80)) + ".pdf") ?? T("Conversation", table: "Composer") + ".pdf"
        return (base as NSString).deletingPathExtension + "." + format.rawValue
    }

    static func markdown(_ conversation: Conversation) -> String {
        let locale = Locale(identifier: Bundle.module.preferredLocalizations.first ?? "en")
        var parts = ["# " + Mention.line(conversation.title),
                     "*" + T("Conversation with Pippa, %@", table: "Composer", conversation.updated.formatted(.dateTime.day().month(.wide).year().locale(locale))) + "*"]
        for message in conversation.messages {
            parts.append("## " + (message.role == .user ? T("You", table: "Composer") : "Pippa"))
            if let selection = message.selection { parts += ["*" + plain(T("Selected text from %@", table: "Island", selection.app)) + "*", quoted(selection.text)] }
            parts += (message.along?.quotes ?? []).map(quoted)
            if !message.text.isEmpty { parts.append(message.role == .user ? message.text : lowered(message.text)) }
            parts += message.cards.compactMap(card)
            var facts = message.files.map { ($0 as NSString).lastPathComponent } + (message.along?.mentions.map(\.title) ?? [])
            if !facts.isEmpty { parts.append("*" + T("With: %@", table: "Composer", facts.map(plain).joined(separator: ", ")) + "*") }
            facts = (message.sources ?? []).map { $0.kind == .web && !$0.location.isEmpty ? "[\(plain($0.name))](\($0.location))" : plain($0.name) }
            if !facts.isEmpty { parts.append("*" + T("Read: %@", table: "Composer", facts.joined(separator: ", ")) + "*") }
            facts = message.receipts.map { [ReceiptRow.title($0), $0.name].filter { !$0.isEmpty }.joined(separator: ": ") }
            if !facts.isEmpty { parts.append("*" + facts.map(plain).joined(separator: " · ") + "*") }
            if let error = message.error { parts.append("*" + plain(error) + "*") }
        }
        return parts.joined(separator: "\n\n") + "\n"
    }

    private static func quoted(_ text: String) -> String {
        text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map { "> " + $0 }.joined(separator: "\n")
    }

    /// An answer's own headings go below "Pippa"; code stays as it is.
    static func lowered(_ text: String) -> String {
        var fence: Substring?
        return text.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            let start = line.drop { $0 == " " }
            if start.hasPrefix("```") || start.hasPrefix("~~~") {
                if fence == nil { fence = start.prefix(3) } else if fence == start.prefix(3) { fence = nil }
                return String(line)
            }
            let marks = start.prefix { $0 == "#" }.count
            guard fence == nil, (1...6).contains(marks), start.dropFirst(marks).first == " " else { return String(line) }
            return String(repeating: "#", count: min(6, marks + 2)) + start.dropFirst(marks)
        }.joined(separator: "\n")
    }

    /// What a card showed, as a list: the answer often says only "here they are".
    private static func card(_ card: ResultCard) -> String? {
        func list(_ title: String, _ rows: [String]) -> String? { rows.isEmpty ? nil : "**\(plain(title))**\n\n" + rows.map { "- " + $0 }.joined(separator: "\n") }
        func line(_ parts: [String?]) -> String { parts.compactMap { $0 }.filter { !$0.isEmpty }.map(plain).joined(separator: " · ") }
        switch card {
        case .calendar(let card): return list(card.title, card.days.flatMap { day in day.entries.map { line([day.label, $0.time, $0.title, $0.location, $0.note]) } })
        case .mail(let card): return list(T("Mails", table: "Composer"), card.items.map { line([$0.subject, $0.sender, $0.dateLabel]) })
        case .reminders(let card): return list(card.title, card.items.map { line([$0.title, $0.dueLabel]) })
        case .mailDraft(let card): return "**\(plain(line([card.subject, card.recipient])))**\n\n" + card.body.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map { "> " + $0 }.joined(separator: "\n")
        case .web(let card): return list(T("Web pages", table: "Composer"), card.items.map { "[\(plain($0.host + ($0.path ?? "")))](\($0.url.absoluteString))" })
        case .fileSearch(let card): return list(T("Files", table: "Composer"), card.items.map { plain($0.url.lastPathComponent) })
        case .preparedFiles(let card): return list(T("Files", table: "Composer"), card.files.map { plain($0.lastPathComponent) })
        case .savedDocument(let card): return list(T("Files", table: "Composer"), [plain(card.url.lastPathComponent)])
        case .fileChange(let card): return list(T("Files", table: "Composer"), [plain(card.url.lastPathComponent)])
        case .photos(let card): return list(T("Photos", table: "Composer"), card.items.map { line([$0.label, $0.dateLabel]) })
        }
    }

    /// A name that is no Markdown.
    private static func plain(_ text: String) -> String {
        Mention.line(text).reduce(into: "") { result, letter in
            if "*_`[]#<>|\\".contains(letter) { result.append("\\") }
            result.append(letter)
        }
    }
}
