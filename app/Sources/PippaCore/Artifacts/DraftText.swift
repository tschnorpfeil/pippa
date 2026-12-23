import Foundation

/// A draft the model wrote into its answer (a fenced block marked `draft`): an email, a letter or a message to copy.
/// Nothing of it is in Mail yet; `MailDraftCard` stands for a draft Mail has.
public struct DraftText: Equatable, Sendable {
    public var recipient: String?
    public var address: String?
    public var subject = ""
    public var body: String

    /// "An:" and "Betreff:" at the top, in any order and both optional, then the text.
    public init(_ source: String) {
        var lines = source.components(separatedBy: "\n")[...]
        while let line = lines.first {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { lines.removeFirst(); continue }
            guard let colon = trimmed.firstIndex(of: ":") else { break }
            let value = trimmed[trimmed.index(after: colon)...].trimmingCharacters(in: CharacterSet(charactersIn: "* "))
            switch trimmed[..<colon].trimmingCharacters(in: CharacterSet(charactersIn: "* ")).lowercased() {
            case "to", "an": (recipient, address) = Self.person(value)
            case "subject", "betreff": subject = value
            default: body = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines); return
            }
            lines.removeFirst()
        }
        body = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// "Anna Weber <anna@example.org>", an address alone, or a name alone.
    private static func person(_ text: String) -> (String?, String?) {
        func isAddress(_ text: String) -> Bool { text.range(of: #"^[^\s<>,;@]+@[^\s<>,;@]+$"#, options: .regularExpression) != nil }
        if let open = text.lastIndex(of: "<"), text.hasSuffix(">") {
            let address = String(text[text.index(after: open)...].dropLast())
            let name = text[..<open].trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
            if isAddress(address) { return (name.isEmpty ? address : name, address) }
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
