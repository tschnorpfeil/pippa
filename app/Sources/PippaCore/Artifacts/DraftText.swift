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

    public enum Action: Sendable { case openInMail, copy }

    /// The buttons of a draft, the main one first: an email goes on in Mail, any other text is there to be copied.
    public var actions: [Action] {
        guard recipient?.isEmpty == false || !subject.isEmpty else { return body.isEmpty ? [] : [.copy] }
        return body.isEmpty ? [.openInMail] : [.openInMail, .copy]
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

/// What the person made of a draft. The answer's text holds their version (`written`), so everything that reads the answer
/// has it; beside it stay the first wording and the three fields as they were typed.
public struct DraftEdit: Codable, Equatable, Sendable {
    /// The place of the draft's block in the answer, and the draft as it was written first.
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

    /// The draft as the text of its block, with the words the first version used for its lines at the top. Read again, it is
    /// the same draft.
    public var written: String {
        guard isChanged else { return source }
        let german = source.range(of: #"(?im)^[*\s]*(an|betreff)[*\s]*:"#, options: .regularExpression) != nil
        // Three backticks at the start of a line would end the block, and the rest of the draft would be out of it.
        var safe = text
        safe.body = body.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n").map { line in
            let start = line.prefix { $0.isWhitespace }
            return line.dropFirst(start.count).hasPrefix("```") ? start + "\u{2019}\u{2019}\u{2019}" + line.dropFirst(start.count + 3) : line
        }.joined(separator: "\n")
        return safe.written(german: german)
    }
}

extension DraftText {
    public init(to: String, subject: String, body: String) {
        // One line each, whatever was pasted: a line break here would end the header in a mail program, and the line in the
        // draft. Read again, the line loses the marks of bold text around it, so they go now.
        func line(_ text: String) -> String { text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: "*").union(.whitespaces)) }
        let name = line(to)
        (recipient, address) = name.isEmpty ? (nil, nil) : Self.person(name)
        self.subject = line(subject)
        self.body = body
    }

    /// The recipient as one line: "Anna Weber <anna@example.org>".
    public var to: String {
        guard let recipient else { return "" }
        return address.map { $0 == recipient ? $0 : "\(recipient) <\($0)>" } ?? recipient
    }

    fileprivate func written(german: Bool) -> String {
        let subject = (german ? "Betreff: " : "Subject: ") + subject
        // Without a line at the top, a body that starts like one ("An: alle") would be read as one.
        guard !to.isEmpty || !self.subject.isEmpty || DraftText(body).to != "" || DraftText(body).subject != "" else { return body }
        return [to.isEmpty ? nil : (german ? "An: " : "To: ") + to, self.subject.isEmpty && !to.isEmpty ? nil : subject, "", body]
            .compactMap { $0 }.joined(separator: "\n")
    }
}
