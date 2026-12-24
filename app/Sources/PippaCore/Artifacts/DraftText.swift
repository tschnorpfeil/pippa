import Foundation

/// A draft the model wrote into its answer (a fenced block marked `draft`): an email, a letter or a message to copy.
/// Nothing of it is in Mail yet; `MailDraftCard` stands for a draft Mail has.
public struct DraftText: Equatable, Sendable {
    public var recipient: String?
    public var address: String?
    public var subject = ""
    public var body: String

    /// "An:" and "Betreff:" at the top, in any order and both optional, then the text. A blank line ends the top: what
    /// follows is the text, whatever it looks like.
    public init(_ source: String) {
        var lines = source.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")[...]
        var headed = false
        while let line = lines.first {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                if headed { break }
                lines.removeFirst()
                continue
            }
            guard let colon = trimmed.firstIndex(of: ":") else { break }
            let value = trimmed[trimmed.index(after: colon)...].trimmingCharacters(in: CharacterSet(charactersIn: "* "))
            switch trimmed[..<colon].trimmingCharacters(in: CharacterSet(charactersIn: "* ")).lowercased() {
            case "to", "an": (recipient, address) = Self.person(value)
            case "subject", "betreff": subject = value
            default: body = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines); return
            }
            headed = true
            lines.removeFirst()
        }
        body = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// "Anna Weber <anna@example.org>", an address alone, or a name alone. Anything else, such as two recipients, is shown
    /// as written and gives no address: an email never opens to only one of them, or to another one.
    fileprivate static func person(_ text: String) -> (String?, String?) {
        func isAddress(_ text: String) -> Bool { text.range(of: #"^[A-Za-z0-9._+-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$"#, options: .regularExpression) != nil }
        if let open = text.lastIndex(of: "<"), text.hasSuffix(">") {
            let address = String(text[text.index(after: open)...].dropLast())
            let name = text[..<open].trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
            if isAddress(address), !name.contains(where: { "<>,;@".contains($0) }) { return (name.isEmpty ? address : name, address) }
        }
        return (text.isEmpty ? nil : text, isAddress(text) ? text : nil)
    }

    /// Opens a new email with this text in the person's mail app. They review and send it there.
    public var mailURL: URL? {
        func encoded(_ text: String) -> String {
            let plain = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
            return text.replacingOccurrences(of: "\n", with: "\r\n").addingPercentEncoding(withAllowedCharacters: plain) ?? ""
        }
        let to = (address ?? "").split(separator: "@").map { encoded(String($0)) }.joined(separator: "@")
        return URL(string: "mailto:\(to)?subject=\(encoded(subject))&body=\(encoded(body))")
    }
}

/// What the person made of a draft. It stays with the answer; the draft as it was written is still in the text.
public struct DraftEdit: Codable, Equatable, Sendable {
    /// The place of the draft's block in the answer, and the draft it was made from: an edit never lands on another one.
    public var block: Int
    public var source: String
    public var to: String
    public var subject: String
    public var body: String

    public init(block: Int, source: String, to: String, subject: String, body: String) {
        self.block = block; self.source = source; self.to = to; self.subject = subject; self.body = body
    }

    /// Nothing was changed yet.
    public init(block: Int, source: String) {
        let draft = DraftText(source)
        self.init(block: block, source: source, to: draft.to, subject: draft.subject, body: draft.body)
    }

    public var text: DraftText { DraftText(to: to, subject: subject, body: body) }
    public var isChanged: Bool { self != DraftEdit(block: block, source: source) }

    /// The draft as the text of its block, with the words the first version used for its lines at the top.
    public var written: String {
        guard isChanged else { return source }
        return text.written(german: source.range(of: #"(?im)^[*\s]*(an|betreff)[*\s]*:"#, options: .regularExpression) != nil)
    }

    /// An answer's blocks with the corrected drafts in place of the first ones.
    public static func apply(_ edits: [DraftEdit], to blocks: [MarkdownBlock]) -> [MarkdownBlock] {
        var blocks = blocks
        for edit in edits where blocks.indices.contains(edit.block) {
            if case .artifact(var draft) = blocks[edit.block], draft.kind == .draft, draft.source == edit.source {
                draft.source = edit.written
                blocks[edit.block] = .artifact(draft)
            }
        }
        return blocks
    }

    /// The same for the answer's own text, for Copy.
    public static func apply(_ edits: [DraftEdit], to text: String) -> String {
        edits.reduce(text) { text, edit in
            guard !edit.source.isEmpty, let range = text.range(of: edit.source) else { return text }
            return text.replacingCharacters(in: range, with: edit.written)
        }
    }
}

extension DraftText {
    public init(to: String, subject: String, body: String) {
        let trimmed = to.trimmingCharacters(in: .whitespacesAndNewlines)
        (recipient, address) = trimmed.isEmpty ? (nil, nil) : Self.person(trimmed)
        // One line each, whatever was pasted: a line break here would end the header in a mail program.
        self.subject = subject.split(whereSeparator: \.isNewline).joined(separator: " ")
        self.body = body
    }

    /// The recipient as one line: "Anna Weber <anna@example.org>".
    public var to: String {
        guard let recipient else { return "" }
        return address.map { $0 == recipient ? $0 : "\(recipient) <\($0)>" } ?? recipient
    }

    fileprivate func written(german: Bool) -> String {
        [to.isEmpty ? nil : (german ? "An: " : "To: ") + to, subject.isEmpty ? nil : (german ? "Betreff: " : "Subject: ") + subject,
         to.isEmpty && subject.isEmpty ? nil : "", body].compactMap { $0 }.joined(separator: "\n")
    }
}
