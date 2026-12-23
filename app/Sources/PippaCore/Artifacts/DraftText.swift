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
    private static func person(_ text: String) -> (String?, String?) {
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
