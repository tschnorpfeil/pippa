import Foundation

// Filling in from the Vault, the one way a value leaves it. The AI writes `{{vault:Label}}` as the text of a field. One card
// shows label, masked value, website and field; after the person's yes and Touch ID or the password the app types the value.
// - The yes belongs to this one step: the values go into it and are not kept, so doing it again asks again. No longer yes for a
//   site covers it, and one that covered everything on the page ends with it.
// - It is a yes to filling in, none to sending: a `submit` in the same call is left to a step, and a card, of its own.
// - The field is on the page itself (`browse` sees no frames), and its form sends to the page's own host.
// - The page checks once more, right before typing, that the field is the same and in sight
//   (`BrowserFormField.isPrivate`, WKBrowserSession.actionScript).
// - What the page hands to the AI afterwards goes through `VaultFilter` (`seen` in PippaMCPBrowser.swift), and nothing else does.
//   The rest (`VaultKind.isKeptFromAI`) an AI can read once the page shows it, and the card says so.
// - What the app writes about a filling (card, journal, notes) has the label and a mask at most, never the value.
// - A `tell` never has a word of the page in it.

extension Vault {
    private static let pattern = #"(?i)\{\s*\{\s*vault\s*:([^{}]*)\}\s*\}"#
    private static let start = { let gap = #"(\s|%(0[9A-D]|20|C2%A0))*"#; return #"(?i)(\{|%7B)"# + gap + #"(\{|%7B)"# + gap + #"vault\b"# }()

    /// Whether a text asks for the Vault, well-formed or not, also inside an address, over several lines or with something
    /// invisible in it.
    public static func mentions(_ text: String) -> Bool {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { !$0.properties.isDefaultIgnorableCodePoint })).range(of: start, options: .regularExpression) != nil
    }

    /// The same for the arguments of a tool. Every text on its own: as JSON a line break is a sign and a letter.
    static func isMentioned(in value: Any) -> Bool {
        switch value {
        case let text as String: mentions(text)
        case let list as [Any]: list.contains(where: isMentioned)
        case let object as [String: Any]: object.contains { mentions($0.key) || isMentioned(in: $0.value) }
        default: false
        }
    }

    /// The names the AI may use, for a page with fields. Never a kind or a value.
    var labels: [String] {
        var bytes = 0
        return ((try? entries()) ?? []).map(\.label).prefix { bytes += $0.utf8.count + 3; return bytes <= 900 }
    }

    /// The text with `entry(label)` in place of every placeholder; `nil` when something in it only looks like one.
    fileprivate static func replacing(_ text: String, _ entry: (String) throws -> String) rethrows -> String? {
        var out = "", rest = text[...]
        while let match = rest.range(of: pattern, options: .regularExpression) {
            let label = rest[match].drop { $0 != ":" }.dropFirst().prefix { $0 != "}" }.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !mentions(String(rest[..<match.lowerBound])) else { return nil }
            out += try rest[..<match.lowerBound] + entry(label)
            rest = rest[match.upperBound...]
        }
        return mentions(String(rest)) ? nil : out + rest
    }
}

extension PippaMCPBrowserTool {
    /// What one card asked for, and the values it showed: only these are typed.
    struct VaultFill {
        let fields: [BrowserFormField], entries: [VaultEntry], values: [UUID: String], site: String
        let title: String, message: String
        /// For the journal: which entries went into which fields, without a mask.
        let record: String
    }
    struct VaultRefusal: Error { let result: PippaMCPToolResult }

    /// A placeholder anywhere but in the text of a field, or from an AI that has no Vault.
    func misplacesVault(_ raw: [String: Any]) -> Bool {
        var rest = raw
        if host.egress == nil, !host.readOnly, host.task == nil {
            if raw["action"] as? String == "fill" { rest["text"] = nil }
            if raw["action"] as? String == "form" { rest["fields"] = (raw["fields"] as? [[String: Any]])?.map { $0.filter { $0.key != "text" } } }
        }
        return Vault.isMentioned(in: rest)
    }

    /// The card for a step that uses the Vault; `nil` for every other step.
    func vaultFill(_ fields: [(element: BrowserElementRef, field: BrowserFormField)], submit: BrowserElementRef?, on page: URL?) throws(VaultRefusal) -> VaultFill? {
        guard fields.contains(where: { !$0.field.choose && Vault.mentions($0.field.text) }) else { return nil }
        guard let page, let site = Self.normalizedHost(page) else { throw Self.refusal(error: "This page can't take entries of the Vault.") }
        guard let entries = try? host.vault.entries() else { throw Self.vaultUnreadable }
        var used: [VaultEntry] = [], values: [UUID: String] = [:], lines: [String] = [], records: [String] = []
        for (element, field) in fields {
            let label = Self.label(element, 60)
            guard !field.choose, Vault.mentions(field.text) else {
                lines.append(Self.formLine(element, field))
                continue
            }
            if Self.isSearch(element) { throw Self.refusal(tell: L("Pippa doesn’t put anything from your Vault into a search field.", table: "Vault")) }
            guard Self.takesText(element) else { throw Self.refusal(error: "Entries of the Vault only go into text fields.") }
            if let raw = element.facts.sendsTo { try Self.staysSafely(raw, on: page) }
            var names: [String] = []
            let shown: String?
            do {
                shown = try Vault.replacing(field.text) { name in
                    guard let entry = entries.first(where: { Vault.same($0.label, name) }) else { throw VaultProblem.gone }
                    if !used.contains(entry) { used.append(entry) }
                    names.append(entry.label)
                    guard let value = try? host.vault.value(entry.id) else { throw VaultProblem.storage }
                    values[entry.id] = value
                    return entry.label + " (" + entry.kind.masked(value) + ")"
                }
            } catch VaultProblem.storage { throw Self.vaultUnreadable } catch {
                let known = host.vault.labels.joined(separator: ", ")
                throw Self.refusal(error: "The Vault has no such entry. " + (known.isEmpty ? "It is empty; the person can add entries in Settings > Vault." : "It has: \(known)."))
            }
            guard let shown else { throw Self.refusal(error: "Write an entry of the Vault as {{vault:Label}}, with a label from vault.") }
            lines.append(L("• “%@”: %@", table: "Tools", label, BrowserWords.typed(shown, 300)))
            records.append(L("%@ into “%@”", table: "Vault", names.joined(separator: ", "), Self.label(noted(element), 60)))
        }
        var message = L("On %@, from your Vault:", table: "Vault", site) + "\n\n" + lines.joined(separator: "\n")
        if let submit, submit.submitsForm, let raw = submit.formAction { try Self.staysSafely(raw, on: page) }
        if page.scheme?.lowercased() != "https" { message += "\n\n" + L("This site isn’t encrypted. Others on the network could read along.", table: "Vault") }
        message += "\n\n" + Self.whatTheAIReads(used.map { entry in (entry.label, values[entry.id].map(entry.kind.isKeptFromAI) ?? false) })
        return VaultFill(fields: fields.map(\.field), entries: used, values: values, site: site, title: L("May Pippa fill this in?", table: "Vault"),
                         message: message, record: L("On %@: %@", table: "Vault", site, records.joined(separator: "; ")))
    }

    /// The one sentence before the yes.
    static func whatTheAIReads(_ entries: [(label: String, isKept: Bool)]) -> String {
        func names(_ isKept: Bool) -> String { entries.filter { $0.isKept == isKept }.map { L("“%@”", table: "Vault", $0.label) }.joined(separator: ", ") }
        if entries.allSatisfy(\.isKept) { return L("If the website shows the complete number, Pippa hides it from the AI, but not parts of it such as the last digits.", table: "Vault") }
        if !entries.contains(where: \.isKept) { return L("Once the website shows it, the AI may read it.", table: "Vault") }
        return L("Pippa hides the complete number of %@ from the AI. It may read %@ once the website shows it.", table: "Vault", names(true), names(false))
    }

    /// After the yes: Touch ID or the password, once per answer, and then the step with the values in it.
    func fillIn(_ fill: VaultFill, snapshot: String) async throws(VaultRefusal) -> BrowserAction {
        let vault = host.vault, turn = turn
        let asking = Task { await vault.unlock(turn: turn, reason: L("fill in “%@” from your Vault", table: "Vault", fill.entries.map(\.label).joined(separator: ", "))) }
        // Stop takes macOS's question away too.
        guard let stop = writes.onStop({ asking.cancel() }) else { asking.cancel(); throw VaultRefusal(result: stopped) }
        let outcome = await asking.value
        writes.forget(stop)
        if writes.snapshot.cancelled { throw VaultRefusal(result: stopped) }
        switch outcome {
        case .unlocked: break
        case .cancelled: throw Self.refusal("cancelled", tell: L("Nothing filled in: the Vault stayed locked.", table: "Vault"))
        case .noPassword: throw Self.refusal(tell: L("The Vault needs a password for your Mac. You can set one in System Settings.", table: "Vault"))
        }
        // The card was a promise about these values. Somebody changed or deleted one meanwhile: nothing is typed.
        do {
            let now = try vault.entries()
            guard try fill.entries.allSatisfy({ try now.contains($0) && vault.value($0.id) == fill.values[$0.id] }) else { throw VaultProblem.gone }
        } catch VaultProblem.storage { throw Self.vaultUnreadable } catch {
            throw Self.refusal(tell: L("Nothing filled in: the entry was changed or deleted in the meantime.", table: "Vault"))
        }
        let fields = fill.fields.map { field in
            guard !field.choose, Vault.mentions(field.text) else { return field }
            var filled = field
            filled.text = Vault.replacing(field.text) { name in
                guard let entry = fill.entries.first(where: { Vault.same($0.label, name) }) else { return "" }
                filled.entries.append(entry.label)
                return (fill.values[entry.id] ?? "").split(whereSeparator: \.isNewline).joined(separator: ", ")
            } ?? ""
            return filled
        }
        return .form(fields: fields, submit: nil, snapshotId: snapshot)
    }

    /// The page is not what the card showed any more.
    static var fieldChanged: PippaMCPToolResult {
        refusal(tell: L("Nothing filled in: the field changed or was covered in the meantime.", table: "Vault")).result
    }
    private static var goesElsewhere: VaultRefusal {
        refusal(tell: L("This form sends to another website, so Pippa doesn’t fill in anything from your Vault.", table: "Vault"))
    }
    private static var vaultUnreadable: VaultRefusal {
        refusal("unavailable", tell: L("The Vault can’t be read right now. Please try again.", table: "Vault"))
    }
    private static func refusal(_ status: String = "blocked", tell: String) -> VaultRefusal {
        VaultRefusal(result: notDone(status, tell: tell, isError: true, next: "Nothing was typed. Repeat the sentence in tell. Do not try another way, and never ask the person for the value."))
    }
    static func refusal(error: String) -> VaultRefusal { VaultRefusal(result: notDone("invalid_arguments", error: error + " Nothing was typed.", isError: true)) }

    /// A form sends to the page's own host, and never unencrypted from a page that is encrypted. A script in it stays on the page.
    private static func staysSafely(_ raw: String, on page: URL) throws(VaultRefusal) {
        guard !raw.isEmpty else { return }
        let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines), relativeTo: page)?.absoluteURL, way = url?.scheme?.lowercased() ?? ""
        if way == "javascript" { return }
        guard let url, ["http", "https"].contains(way), normalizedHost(url) == normalizedHost(page) else { throw goesElsewhere }
        guard way == "https" || page.scheme?.lowercased() != "https" else {
            throw refusal(tell: L("This form sends unencrypted, so Pippa doesn’t fill in anything from your Vault.", table: "Vault"))
        }
    }

    /// What is typed into a search goes into an address, and from there into histories.
    private static func isSearch(_ element: BrowserElementRef) -> Bool {
        element.type?.lowercased() == "search" || element.role.lowercased() == "searchbox"
            || element.name.range(of: #"(?i)^\W*(search|suche|suchen|suchbegriff|query|q)\b"#, options: .regularExpression) != nil
    }

    static func takesVault(_ page: BrowserSnapshot) -> Bool { page.refs.contains { takesText($0) && !isSensitive($0) && !isSearch($0) } }
}
