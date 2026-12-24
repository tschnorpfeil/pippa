import Foundation
import PippaCore

/// The Vault: made-up numbers, a store in memory and a stand-in for Touch ID. The page itself (covered and changed fields)
/// is checked in the app with real pages (`VaultPageChecks`, `Pippa --check-browser`).
private let iban = "DE89370400440532013000"
private let ibanInGroups = "DE89 3704 0044 0532 0130 00"
private let card = "4111111111111111"

/// Not the filter's own way of looking: only ASCII letters and digits, in lower case.
private func bare(_ text: String) -> String { String(text.lowercased().unicodeScalars.filter { $0.isASCII && ($0.properties.isAlphabetic || $0.properties.numericType != nil) }) }
private func holds(_ text: String, _ number: String = iban) -> Bool { bare(text).contains(bare(number)) }

private final class StandInUnlock: VaultUnlocking, @unchecked Sendable {
    let asked = LockedBox<[String]>([]), wasTakenAway = LockedBox(false)
    let outcome = LockedBox(VaultUnlockOutcome.unlocked)
    /// Runs while macOS's question is open.
    let whileAsking = LockedBox<(@Sendable () async -> Void)?>(nil)
    /// Waits like the real question: until its task is cancelled.
    let staysOpen = LockedBox(false)
    func unlock(reason: String) async -> VaultUnlockOutcome {
        asked.mutate { $0.append(reason) }
        await whileAsking.value?()
        if staysOpen.value {
            try? await Task.sleep(for: .seconds(10))
            wasTakenAway.mutate { $0 = Task.isCancelled }
            return .cancelled
        }
        return outcome.value
    }
}

private struct SilentStore: VaultStoring {
    struct NoAnswer: Error {}
    var lists = false
    func entries() throws -> [VaultEntry] { if lists { return [VaultEntry(label: "IBAN", kind: .iban)] }; throw NoAnswer() }
    func value(_ id: UUID) throws -> String? { nil }
    func save(_ entry: VaultEntry, value: String) throws { throw NoAnswer() }
    func delete(_ id: UUID) throws { throw NoAnswer() }
}

private func filled(_ vault: Vault) throws {
    try vault.save(label: "IBAN", kind: .iban, value: ibanInGroups)
    try vault.save(label: "Karte", kind: .card, value: card)
    try vault.save(label: "Name", kind: .name, value: "Erika Beispiel")
    try vault.save(label: "Kurze Nummer", kind: .customerNumber, value: "K-4711")
}

private final class VaultWorld: @unchecked Sendable {
    let vault: Vault, unlock = StandInUnlock(), browser: DemoBrowserOperator, tools: PippaMCPTools, turns = PippaMCPTurns()
    let turn = LockedBox(PippaMCPTurn())
    let cards = LockedBox<[(kind: String, title: String, message: String)]>([]), notes = LockedBox<[String]>([]), wire = LockedBox("")
    let yes = LockedBox(true), whileAsking = LockedBox<(@Sendable () async -> Void)?>(nil)

    init(store: any VaultStoring = MemoryVaultStore(), isFilled: Bool = true, journal: Executor? = nil, egress: PippaMCPEgress? = nil, online: DemoBrowserOperator? = nil, page: @escaping DemoBrowserOperator.Page) {
        vault = Vault(store: store, unlock: unlock)
        browser = online ?? DemoBrowserOperator(page: page)
        var host = PippaMCPHost.demo()
        host.vault = vault
        host.turns = turns
        host.browser = browser
        host.reminderJournal = journal
        host.egress = egress
        host.browserPatience = .milliseconds(100)
        host.resolveHostIsPrivate = { _ in false }
        host.confirmBrowser = { [cards, yes, whileAsking] action, title, message in
            cards.mutate { $0.append((action, title, message)) }
            if action == "vault" { await whileAsking.value?() }
            return yes.value
        }
        host.onRead = { [notes] note in notes.mutate { $0.append(note.line) } }
        tools = PippaMCPTools(host: host)
        turns.begin(turn.value)
        if isFilled { try? filled(vault) }
    }
    func nextAnswer() { turn.mutate { $0 = PippaMCPTurn() }; turns.begin(turn.value) }

    func rpc(_ method: String, _ params: [String: Any]) async -> [String: Any] {
        let body = try! JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": method, "params": params])
        let reply = await tools.handle(body) ?? Data()
        wire.mutate { $0 += String(decoding: reply, as: UTF8.self) + "\n" }
        return (try? JSONSerialization.jsonObject(with: reply) as? [String: Any]) ?? [:]
    }
    @discardableResult
    func call(_ tool: String, _ arguments: [String: Any]) async -> (json: [String: Any], data: [String: Any], text: String) {
        let result = await rpc("tools/call", ["name": tool, "arguments": arguments])["result"] as? [String: Any]
        let text = ((result?["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        let json = (try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]) ?? [:]
        return (json, json["data"] as? [String: Any] ?? [:], text)
    }
    @discardableResult
    func browse(_ arguments: [String: Any]) async -> (json: [String: Any], data: [String: Any], text: String) { await call("browse", arguments) }
    var vaultCards: [(kind: String, title: String, message: String)] { cards.value.filter { $0.kind == "vault" } }
    /// What was typed from the Vault, step by step.
    var typed: [[String]] {
        browser.actions.compactMap { if case .form(let fields, _, _) = $0, fields.contains(where: \.isPrivate) { fields.map(\.text) } else { nil } }
    }
}

private func field(_ ref: String = "@e1", _ name: String = "IBAN", type: String? = "text", role: String = "textbox", value: String? = nil, sendsTo: String? = nil) -> BrowserElementRef {
    var element = BrowserElementRef(ref: ref, role: role, name: name, type: type, value: value)
    element.facts.inForm = true
    element.facts.sendsTo = sendsTo
    return element
}
private func page(_ elements: [BrowserElementRef], title: String = "Seite", text: String = "Kontakt") -> DemoBrowserOperator.Page {
    { url, id in BrowserSnapshot(snapshotId: id, url: url.absoluteString, title: title, text: text, refs: elements) }
}

func runVaultChecks() async {
    let address = "https://shop.example.org/konto"
    let useIBAN = "{{vault:IBAN}}"

    // MARK: The filter

    check("Vault filter: a complete number goes in every formatting a page may give it") {
        let vault = Vault(store: MemoryVaultStore(), unlock: NothingToUnlock())
        try filled(vault)
        let wide = String(String.UnicodeScalarView(iban.unicodeScalars.map { Unicode.Scalar($0.value + 0xFEE0)! }))
        let invisible = iban.map(String.init)
        func each(_ mark: String) -> String { invisible.joined(separator: mark) }
        func groups(_ mark: String) -> String { ibanInGroups.replacingOccurrences(of: " ", with: mark) }
        let forms: [(String, String)] = [
            ("as it is", iban), ("groups", ibanInGroups), ("lower case", iban.lowercased()), ("each on its own", each(" ")), ("hyphens", groups("-")), ("dots", groups(".")),
            ("slashes", groups("/")), ("no-break spaces", groups("\u{00A0}")), ("narrow spaces", groups("\u{202F}")), ("tabs", groups("\t")), ("lines", groups("\n")), ("Windows lines", groups("\r\n")),
            ("zero-width spaces", each("\u{200B}")), ("soft hyphens", each("\u{00AD}")), ("word joiners", each("\u{2060}")), ("direction marks", each("\u{202E}\u{2066}")), ("variation selectors", each("\u{FE0F}")),
            ("tag characters", each("\u{E0041}")), ("fillers", each("\u{3164}")), ("combining marks", each("\u{0301}")), ("full width", wide),
            ("Arabic digits", iban.replacingOccurrences(of: "3", with: "٣")), ("mathematical digits", iban.replacingOccurrences(of: "0", with: "𝟎")), ("circled digits", iban.replacingOccurrences(of: "4", with: "④")),
            ("a table", groups(" | ")), ("a list", groups("\n• ")), ("Markdown", groups("** **")), ("an address", groups("%20")), ("an address with plus", groups("+")), ("an escaped no-break space", groups("%C2%A0")),
            ("percent signs all over", iban.utf8.map { "%" + String($0, radix: 16) }.joined()), ("JSON", groups("\\u00a0")), ("JSON in JSON", groups("\\\\u00a0")), ("JSON lines", groups("\\n")),
            ("HTML spaces", groups("&nbsp;")), ("HTML numbers", iban.unicodeScalars.map { "&#\($0.value);" }.joined()), ("HTML hex", iban.unicodeScalars.map { "&#x\(String($0.value, radix: 16));" }.joined()),
            ("tags", groups("</b><b>")), ("tags with attributes", groups("</span><span class=\"x\" data-n=\"17\">")), ("words around it", "Konto\(iban)Ende"), ("a field", "\"iban\":\"\(iban)\""),
        ]
        let missed = forms.filter { vault.clean("Vor " + $0.1 + " nach") != "Vor [Vault IBAN] nach" && holds(vault.clean("Vor " + $0.1 + " nach")) || vault.clean("Vor " + $0.1 + " nach").contains("0130") || !vault.clean($0.1).contains("[Vault IBAN]") }
        if !missed.isEmpty { print("  missed: \(missed.map(\.0).joined(separator: ", "))") }
        return missed.isEmpty
    }

    check("Vault filter: nothing partial is touched, and what is not a number of the Vault stays word for word") {
        let vault = Vault(store: MemoryVaultStore(), unlock: NothingToUnlock())
        try filled(vault)
        let kept = ["endet auf 3000", "DE89 3704 0044 0532 0130", "DE89 3704 0044 0532 0130 01", "DE89 **** **** **** **** 00", "4111 1111 1111 1112", "Erika Beispiel", "K-4711",
                    "Umsatz 1.234,56 € \u{200B}am 24.12.2026 👩‍👩‍👧 a\u{0301} \r\n<b>x</b> %20 &amp; \\u00e4", ""]
        return kept.allSatisfy { Array(vault.clean($0).unicodeScalars) == Array($0.unicodeScalars) }
    }

    check("Vault filter: twice in a text, two numbers side by side, and one spread over several texts") {
        let vault = Vault(store: MemoryVaultStore(), unlock: NothingToUnlock())
        try filled(vault)
        let both = vault.clean("\(iban) \(ibanInGroups), \(card)")
        let spread = vault.clean(["Konto DE89 3704", "0044 0532", "0130 00 Ende"])
        return both == "[Vault IBAN] [Vault IBAN], [Vault Karte]" && spread == ["Konto [Vault IBAN]", "", " Ende"]
            && vault.clean(iban, named: false) == "[private]" && vault.clean(["a", "b"]) == ["a", "b"]
    }

    check("Vault filter: a long text takes no time worth mentioning") {
        let vault = Vault(store: MemoryVaultStore(), unlock: NothingToUnlock())
        try filled(vault)
        let text = String(repeating: "Zeile mit 4111 und DE89 %20 &nbsp; <b>Wort</b> ", count: 20_000) + iban
        let start = ContinuousClock.now
        let cleaned = vault.clean(text)
        let took = ContinuousClock.now - start
        if took > .seconds(8) { print("  took \(took) for \(text.utf8.count) bytes") }
        return cleaned.hasSuffix("[Vault IBAN]") && took < .seconds(8)
    }

    check("Vault filter: a Keychain that doesn't answer holds back every text with a long number, not the rest") {
        for store in [SilentStore(), SilentStore(lists: true)] {
            let vault = Vault(store: store, unlock: NothingToUnlock())
            guard vault.clean("Konto " + iban).contains("not passed on"), vault.clean("Guten Tag") == "Guten Tag", vault.clean("Seite 3") == "Seite 3" else { return false }
        }
        return true
    }

    // MARK: Entries

    check("Vault entries: IBAN, card and ID numbers are checked, and which entries an AI may read follows the one rule") {
        let vault = Vault(store: MemoryVaultStore(), unlock: NothingToUnlock())
        func problem(_ kind: VaultKind, _ value: String) -> VaultProblem? {
            do { try vault.save(label: "Probe", kind: kind, value: value); return .storage } catch { return error as? VaultProblem }
        }
        guard problem(.iban, "DE89 3704 0044 0532 0130 01") == .wrongIBAN, problem(.idNumber, "Steuernummer 1234") == .valueTooShort, problem(.iban, "DE89 3704") == .incompleteIBAN(nil), problem(.iban, "DE89 3704 0044 0532 0130 0") == .incompleteIBAN(22),
              problem(.card, "4111 1111 1111 1112") == .invalidCard, problem(.idNumber, "12345") == .valueTooShort, problem(.email, "erika") == .invalidEmail,
              problem(.phone, "abc") == .invalidPhone, problem(.other, "  \n ") == .emptyValue, problem(.other, String(repeating: "a", count: 501)) == .valueTooLong,
              try vault.entries().isEmpty else { return false }
        let kept: [(VaultKind, String)] = [(.iban, iban), (.card, card), (.insuranceNumber, "A123456780"), (.idNumber, "L01X00T47"), (.other, "Vertrag 12345-6789"), (.customerNumber, "123456789"), (.phone, "+49 170 1234567")]
        let read: [(VaultKind, String)] = [(.name, "Erika Beispiel 1234567890"), (.address, "Musterweg 12, 12345 Musterstadt"), (.birthday, "1.2.1980"), (.customerNumber, "12345678"), (.other, "abcdefghijkl"), (.email, "erika@example.org")]
        return kept.allSatisfy { $0.0.isKeptFromAI($0.1) } && !read.contains { $0.0.isKeptFromAI($0.1) }
    }

    check("Vault entries: the mask shows the last four at most, and the first letters of words") {
        VaultKind.iban.masked(iban) == "•••• 3000" && VaultKind.card.masked(card) == "•••• 1111" && VaultKind.customerNumber.masked("4711") == "••••"
            && VaultKind.name.masked("Erika Beispiel") == "E••• B•••" && VaultKind.address.masked("Musterweg 12\n12345 Musterstadt") == "M••• •• •• M•••"
            && VaultKind.iban.display(iban) == ibanInGroups
    }

    check("Vault entries: a name with a long number, the entry itself, brackets, or one that is taken is refused; editing and deleting reach the filter at once") {
        let vault = Vault(store: MemoryVaultStore(), unlock: NothingToUnlock())
        let entry = try vault.save(label: "IBAN", kind: .iban, value: iban)
        func problem(_ label: String, _ value: String = "Musterverein", _ kind: VaultKind = .other) -> VaultProblem? {
            do { try vault.save(label: label, kind: kind, value: value); return .storage } catch { return error as? VaultProblem }
        }
        guard problem("Konto 370400440") == .labelHoldsNumber, problem("Konto ٣٧٠٤٠٠") == .labelHoldsNumber, problem("Der Muster-Verein") == .labelHoldsNumber, problem("a}}b") == .labelCharacters,
              problem("Kon\u{200B}to") == .labelCharacters, problem("iban") == .labelTaken, problem(" ") == .emptyLabel, problem(String(repeating: "x", count: 41)) == .labelTooLong else { return false }
        guard vault.clean(iban) == "[Vault IBAN]" else { return false }
        try vault.save(entry.id, label: "Sparbuch", kind: .iban, value: "GB82 WEST 1234 5698 7654 32")
        guard vault.clean(iban) == iban, vault.clean("GB82WEST12345698765432") == "[Vault Sparbuch]" else { return false }
        try vault.delete(entry.id)
        return try vault.clean("GB82WEST12345698765432") == "GB82WEST12345698765432" && vault.entries().isEmpty
    }

    // MARK: What a page can find out

    /// What the AI reads of a page that shows these texts, one for each.
    func shown(_ texts: [String], filling: (Vault) throws -> Void = filled) async -> [String] {
        let w = VaultWorld(isFilled: false, page: page([], text: texts.map { "<<\($0)>>" }.joined(separator: "\nq ")))
        try? filling(w.vault)
        var seen = await w.browse(["action": "open", "url": address]), whole = "", calls = 1
        while calls < 200 {
            let part = seen.data["text"] as? String ?? ""
            guard let from = seen.data["more_from"] as? Int else { whole += part; break }
            whole += part.hasSuffix(" …") ? String(part.dropLast(2)) : part
            seen = await w.browse(["action": "read", "from": from]); calls += 1
        }
        return whole.components(separatedBy: "<<").dropFirst().map { $0.components(separatedBy: ">>")[0] }
    }

    await checkAsync("Vault oracle: a page that knows a card's issuer and last four digits learns nothing about the rest from what is taken out") {
        func isValid(_ digits: String) -> Bool { digits.reversed().compactMap(\.wholeNumberValue).enumerated().reduce(0) { $0 + ($1.offset % 2 == 0 ? $1.element : $1.element * 2 / 10 + $1.element * 2 % 10) } % 10 == 0 }
        let all = (0..<10_000).map { "41111111" + String(format: "%04d", $0) + "1111" }.filter(isValid)
        let seen = await shown(all)
        return all.count == 1000 && all.contains(card) && seen.count == all.count && Set(seen) == ["[private]"]
    }

    await checkAsync("Vault oracle: known digits set wrong on purpose, and then one unknown digit after the other, tell nothing either") {
        // With 0, 1, … 8 of the eight known digits right: whether a guess is taken out must not depend on an unknown digit.
        for (number, known) in [(card, 8), (iban, 11)] {
            var guesses: [String] = []
            for right in 0...known {
                for place in known..<number.count {
                    for digit in "0123456789" {
                        guesses.append(String(number.enumerated().map { index, character in
                            index == place ? digit : index < right ? character : character.isNumber ? (character == "9" ? "8" : "9") : character
                        }))
                    }
                }
            }
            let apart = String(repeating: "x", count: number.count)
            let seen = await shown(guesses.map { apart + $0 + apart }).map { $0.contains("[private]") }
            guard seen.count == guesses.count else { return false }
            let step = 10 * (number.count - known)
            for at in stride(from: 0, to: seen.count, by: step) where Set(seen[at..<(at + step)]).count != 1 { print("  \(number.prefix(2)): \(at / step) known digits right tell the others"); return false }
        }
        return true
    }

    await checkAsync("Vault oracle: the replacement on a page is the same for every entry, and other numbers stay") {
        let kept = ["4111 2222 3333 4444", "DE02 1203 0000 0000 2020 51", "24.12.2026 10:30", "1.234,56 €", "4111 1111 1111 111", "3000", "Erika Beispiel"]
        let seen = await shown([iban, ibanInGroups, card, "x" + card + "y"] + kept)
        // The check digits of an IBAN would tell about its second half.
        let checkDigits = await shown((0...99).map { "DE" + String(format: "%02d", $0) + iban.dropFirst(4) })
        return seen == ["[private]", "[private]", "[private]", "x[private]y"] + kept && checkDigits.count == 100 && Set(checkDigits) == ["[private]"]
    }

    await checkAsync("Vault notations: a phone number with and without country code, and a number without the words it was saved with") {
        let phones = ["0170 1234567", "+49 170 1234567", "0049 170 1234567", "+49 (0)170 1234567", "49170/1234567"]
        for saved in phones.prefix(4) {
            let seen = await shown(phones) { try $0.save(label: "Handy", kind: .phone, value: saved) }
            guard seen.count == phones.count, seen.allSatisfy({ !holds($0, "1234567") }) else { print("  \(saved): \(seen)"); return false }
        }
        let numbers: [(String, VaultKind, String)] = [("Kd.-Nr. 1234567890", .customerNumber, "1234567890"), ("Kd.-Nr.1234567890", .customerNumber, "1234567890"), ("Vertrag: SW-4711-20931 (Strom)", .other, "SW 4711 20931"),
                                                      ("Steuernummer 217/5950/0021", .idNumber, "217 5950 0021"), ("Ausweis L01X00T47 gültig bis 2030", .idNumber, "L01X00T47"), ("12 345678 M 012", .insuranceNumber, "12345678M012")]
        for (saved, kind, there) in numbers {
            let seen = await shown(["Nr. \(there) Ende"]) { try $0.save(label: "Eintrag", kind: kind, value: saved) }
            guard seen == ["Nr. [private] Ende"], kind.isKeptFromAI(saved) else { print("  \(saved): \(seen)"); return false }
        }
        return true
    }

    check("Vault notations: the card promises nothing where a website can write an entry differently") {
        !VaultKind.other.isKeptFromAI("Vertrag 123") && !VaultKind.customerNumber.isKeptFromAI("Kundennummer 4711") && !VaultKind.email.isKeptFromAI("erika1980@example.org")
            && VaultKind.other.isKeptFromAI("Vertrag 12345-6789") && VaultKind.phone.isKeptFromAI("0170 1234567")
    }

    // MARK: Every road to the AI

    await checkAsync("Vault roads: address, title, text, parts, names, values, what is on screen and what is new: no complete number in any reply of browse") {
        let spaced = "&"
        let text = String(repeating: "Ihr Konto \(ibanInGroups) und die Karte 4111 1111 1111 1111. ", count: 160)
        let w = VaultWorld { url, id in
            var page = BrowserSnapshot(snapshotId: id, url: address + "?iban=" + ibanInGroups.replacingOccurrences(of: " ", with: "%20") + spaced + "n=\(id)", title: "Konto \(iban) \(id)", text: text + id,
                                       refs: [field(value: ibanInGroups), field("@e2", "DE89 3704 0044", value: "0532 0130 00"), field("@e3", "Teil 1", value: "4111 1111"), field("@e4", "", value: "11111111"),
                                              BrowserElementRef(ref: "@e5", role: "button", name: "Überweisen von \(iban)"), BrowserElementRef(ref: "@e6", role: "tab \(iban)", name: "Umsätze")])
            page.view = BrowserView(text: "Auf dem Schirm: \(ibanInGroups)", atEnd: false)
            return page
        }
        let first = await w.browse(["action": "open", "url": address])
        var from = 0, whole = "", parts = 0
        while parts < 20 {
            let part = await w.browse(["action": "read", "from": from])
            whole += part.data["text"] as? String ?? ""
            parts += 1
            guard let next = part.data["more_from"] as? Int, next > from else { break }
            from = next
        }
        for step in [["action": "snapshot"], ["action": "scroll"], ["action": "wait"], ["action": "click", "ref": "@e5"], ["action": "fill", "ref": "@e1", "text": iban], ["action": "back"],
                     ["action": "wait", "text": iban], ["action": "click", "ref": iban], ["action": iban], ["action": "open", "url": "https://example.org/" + iban], ["action": "open", "url": "ftp://" + iban]] { await w.browse(step) }
        // Cut into parts only after the filter: no piece of a number is left at a seam.
        let isWhole = !whole.contains("DE89") && !whole.contains("3704") && !whole.contains("0130") && !bare(whole).contains("41111111")
        return first.json["done"] as? Bool == true && parts > 2 && isWhole && w.wire.value.contains("[private]")
            && !holds(w.wire.value) && !holds(w.wire.value, card) && !w.wire.value.contains("[Vault")
    }

    await checkAsync("Vault roads: a saved file read back, every other tool, an unknown tool and method, and structured content") {
        let w = VaultWorld(page: page([]))
        let folder = dir("vault-files"), pdf = folder.appendingPathComponent("Auszug.pdf"), txt = folder.appendingPathComponent("umsaetze.csv")
        makePDF(["Kontoauszug\nIBAN \(ibanInGroups)\nSaldo 12,00 Euro"], at: pdf)
        write("Konto;Betrag\n\(iban);12,00\n", txt)
        let read = await w.call("read_document", ["path": pdf.path]), table = await w.call("read_document", ["path": txt.path])
        for (tool, arguments) in [("compute", ["op": iban]), (iban, [:]), ("calendar_read", ["period": iban]), ("mail_search", ["query": iban]), ("notes_read", ["query": iban]), ("contacts_search", ["query": iban]),
                                  ("read_document", ["path": "/tmp/\(iban).pdf"]), ("reminder_add", ["title": "Zahlen an \(iban)"])] as [(String, [String: Any])] { await w.call(tool, arguments) }
        _ = await w.rpc(iban, [:])
        let list = await w.rpc("tools/list", [:])
        return read.text.contains("[Vault IBAN]") && read.text.contains("12,00") && table.text.contains("[Vault IBAN]") && !holds(w.wire.value)
            && ((list["result"] as? [String: Any])?["tools"] as? [Any])?.isEmpty == false
    }

    await checkAsync("Vault roads: what Pi is about to send, with earlier turns: the app cleans it, and says when there is nothing to take out") {
        let w = VaultWorld(page: page([])), empty = VaultWorld(isFilled: false, page: page([])), silent = VaultWorld(store: SilentStore(), page: page([]))
        func result(_ world: VaultWorld, _ texts: [String]) async -> (Bool?, [String]) {
            let result = await world.rpc("pippa/clean", ["texts": texts])["result"] as? [String: Any]
            return (result?["active"] as? Bool, result?["texts"] as? [String] ?? [])
        }
        let turns = await result(w, ["Meine IBAN ist \(ibanInGroups).", "Gut.", "{\"path\":\"/tmp/\(iban).txt\"}"]), none = await result(empty, [iban]), withheld = await result(silent, [iban, "Hallo"])
        return turns == (true, ["Meine IBAN ist [Vault IBAN].", "Gut.", "{\"path\":\"/tmp/[Vault IBAN].txt\"}"]) && none == (false, [iban])
            && withheld.0 == true && withheld.1.first?.contains("not passed on") == true && withheld.1.last == "Hallo"
    }

    await checkAsync("Vault roads: run journal, diagnostics log and the name of a saved file") {
        // These three use the app's own Vault, which is in memory in a check.
        let entry = try Vault.shared.save(label: "IBAN", kind: .iban, value: iban)
        defer { try? Vault.shared.delete(entry.id) }
        let journal = try Executor(baseDirectory: root.appendingPathComponent("vault-journal-" + UUID().uuidString))
        let button = BrowserElementRef(ref: "@e1", role: "button", name: "Senden", submitsForm: true)
        let w = VaultWorld(journal: journal, page: page([field("@e2", "Notiz"), button]))
        await w.browse(["action": "open", "url": address])
        await w.browse(["action": "fill", "ref": "@e2", "text": "An " + ibanInGroups])
        await w.browse(["action": "fill", "ref": "@e2", "text": useIBAN])
        let rows = try await journal.runActions(run: w.turn.value.id)
        let marker = UUID().uuidString.prefix(8)
        DiagnosticsLog.shared.event("vault-check", ["note": "\(marker) \(ibanInGroups)"])
        DiagnosticsLog.shared.flush()
        let log = (try? String(contentsOf: DiagnosticsLog.shared.fileURL, encoding: .utf8)) ?? ""
        let name = BrowserDownloads.fileName("Auszug_\(iban).pdf", fallback: "Datei")
        return rows.count == 2 && rows.allSatisfy { !holds($0.label) } && rows[1].label.contains("IBAN") && !rows[1].label.contains("3000")
            && log.contains(marker) && !holds(log) && !holds(name) && name.hasSuffix(".pdf")
    }

    // MARK: Filling in

    await checkAsync("Vault fill: the AI gets names with a page that has fields; one card, one unlock, the value goes into the page and into nothing else") {
        let w = VaultWorld(page: page([field()]))
        let opened = await w.browse(["action": "open", "url": address])
        let done = await w.browse(["action": "fill", "ref": "@e1", "text": useIBAN])
        guard let card = w.vaultCards.first else { print("  no card: \(done.text)"); return false }
        let names = opened.json["vault"] as? [String]
        return names == ["IBAN", "Karte", "Kurze Nummer", "Name"] && (opened.json["vault_use"] as? String)?.contains("{{vault:Name}}") == true
            && !opened.text.contains("4711") && !opened.text.contains("Erika") && w.cards.value.map(\.kind) == ["open", "vault"]
            && card.message.contains("shop.example.org") && card.message.contains("“IBAN”: IBAN (•••• 3000)") && !holds(card.message)
            && card.message.contains(L("If the website shows the complete number, Pippa hides it from the AI, but not parts of it such as the last digits.", table: "Vault"))
            && w.unlock.asked.value.count == 1 && !holds(w.unlock.asked.value[0]) && w.typed == [[iban]] && done.json["done"] as? Bool == true
            && !holds(w.wire.value) && !holds(w.notes.value.joined()) && !w.browser.askedAbout.contains { $0.map { holds("\($0)") } ?? false }
    }

    await checkAsync("Vault fill: a page without fields gives no names, and neither does an empty Vault") {
        let w = VaultWorld(page: page([BrowserElementRef(ref: "@e1", role: "button", name: "OK"), field("@e2", "Suche", type: "search"), field("@e3", "Kennwort", type: "password")]))
        let empty = VaultWorld(isFilled: false, page: page([field()]))
        let a = await w.browse(["action": "open", "url": address]), b = await empty.browse(["action": "open", "url": address])
        return a.json["done"] as? Bool == true && b.json["done"] as? Bool == true && a.json["vault"] == nil && b.json["vault"] == nil
    }

    await checkAsync("Vault fill: a whole form on one card, with plain text next to entries, and the sentence about what the AI may read") {
        let send = BrowserElementRef(ref: "@e4", role: "button", name: "Weiter", submitsForm: true, formAction: address)
        let w = VaultWorld(page: page([field("@e1", "Kontoinhaber"), field(), field("@e3", "Betreff")].enumerated().map { index, element in
            var element = element; element.ref = "@e\(index + 1)"; return element
        } + [send]))
        await w.browse(["action": "open", "url": address])
        await w.browse(["action": "form", "fields": [["ref": "@e1", "text": "{{vault:Name}}"], ["ref": "@e2", "text": "IBAN: {{ vault: iban }}"], ["ref": "@e3", "text": "Miete"]], "submit": "@e4"])
        let message = w.vaultCards.first?.message ?? ""
        return w.typed == [["Erika Beispiel", "IBAN: " + iban, "Miete"]] && w.unlock.asked.value.count == 1
            && message.contains("E••• B•••") && !message.contains("Erika") && message.contains("Miete") && message.contains("“Weiter”")
            && message.contains(L("Pippa hides the complete number of %@ from the AI. It may read %@ once the website shows it.", table: "Vault", "“IBAN”", "“Name”"))
    }

    await checkAsync("Vault fill: a yes counts once. Every step has its card; macOS asks once per answer, and again in the next") {
        let w = VaultWorld(page: page([field()]))
        await w.browse(["action": "open", "url": address])
        for _ in 0..<2 { await w.browse(["action": "fill", "ref": "@e1", "text": useIBAN]) }
        guard w.vaultCards.count == 2, w.unlock.asked.value.count == 1, w.typed.count == 2 else { print("  \(w.vaultCards.count) cards, \(w.unlock.asked.value.count) unlocks"); return false }
        w.nextAnswer()
        await w.browse(["action": "fill", "ref": "@e1", "text": useIBAN])
        w.yes.mutate { $0 = false }
        await w.browse(["action": "fill", "ref": "@e1", "text": useIBAN])
        return w.vaultCards.count == 4 && w.unlock.asked.value.count == 2 && w.typed.count == 3
    }

    await checkAsync("Vault fill: no, a cancelled Touch ID and a Mac without a password type nothing; a failed unlock is not remembered") {
        let w = VaultWorld(page: page([field()]))
        await w.browse(["action": "open", "url": address])
        w.yes.mutate { $0 = false }
        await w.browse(["action": "fill", "ref": "@e1", "text": useIBAN])
        guard w.unlock.asked.value.isEmpty, w.typed.isEmpty else { return false }
        w.yes.mutate { $0 = true }
        for outcome in [VaultUnlockOutcome.cancelled, .noPassword] {
            w.unlock.outcome.mutate { $0 = outcome }
            let refused = await w.browse(["action": "fill", "ref": "@e1", "text": useIBAN])
            guard w.typed.isEmpty, refused.json["done"] as? Bool != true, (refused.json["tell"] as? String)?.isEmpty == false else { return false }
        }
        w.unlock.outcome.mutate { $0 = .unlocked }
        await w.browse(["action": "fill", "ref": "@e1", "text": useIBAN])
        return w.unlock.asked.value.count == 3 && w.typed.count == 1
    }

    await checkAsync("Vault fill: Stop on the card, and Stop while macOS asks, type nothing; the question goes away") {
        let onCard = VaultWorld(page: page([field()]))
        await onCard.browse(["action": "open", "url": address])
        onCard.whileAsking.mutate { $0 = { [weak onCard] in onCard?.turn.value.cancelWrites() } }
        await onCard.browse(["action": "fill", "ref": "@e1", "text": useIBAN])
        guard onCard.vaultCards.count == 1, onCard.unlock.asked.value.isEmpty, onCard.typed.isEmpty else { return false }
        let onUnlock = VaultWorld(page: page([field()]))
        await onUnlock.browse(["action": "open", "url": address])
        onUnlock.unlock.staysOpen.mutate { $0 = true }
        let step = Task { await onUnlock.browse(["action": "fill", "ref": "@e1", "text": useIBAN]).text }
        while onUnlock.unlock.asked.value.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        let start = ContinuousClock.now
        onUnlock.turn.value.cancelWrites()
        _ = await step.value
        return onUnlock.typed.isEmpty && onUnlock.unlock.wasTakenAway.value && ContinuousClock.now - start < .seconds(5)
    }

    await checkAsync("Vault fill: another page, or the entry changed or gone, between card and typing: nothing is typed, and one sentence says so") {
        let words = L("Nothing filled in: the field changed or was covered in the meantime.", table: "Vault")
        for isCard in [true, false] {
            let w = VaultWorld(page: page([field()]))
            await w.browse(["action": "open", "url": address])
            let change: @Sendable () async -> Void = { [weak w] in _ = try? await w?.browser.perform(.snapshot) }
            if isCard { w.whileAsking.mutate { $0 = change } } else { w.unlock.whileAsking.mutate { $0 = change } }
            let refused = await w.browse(["action": "fill", "ref": "@e1", "text": useIBAN])
            let value = await w.browser.currentSnapshot()?.refs.first?.value
            guard value == nil, refused.json["tell"] as? String == words else { print("  \(isCard ? "card" : "unlock"): \(refused.text)"); return false }
        }
        let gone = VaultWorld(page: page([field()]))
        await gone.browse(["action": "open", "url": address])
        gone.whileAsking.mutate { $0 = { [weak gone] in
            guard let vault = gone?.vault, let entry = try? vault.entries().first(where: { $0.label == "IBAN" }) else { return }
            try? vault.delete(entry.id)
            _ = try? vault.save(label: "IBAN", kind: .iban, value: "GB82 WEST 1234 5698 7654 32")
        } }
        let refused = await gone.browse(["action": "fill", "ref": "@e1", "text": useIBAN])
        return gone.typed.isEmpty && refused.json["done"] as? Bool != true
    }

    await checkAsync("Vault fill: search fields, forms that send elsewhere, lists, code fields and unknown names are refused before any card") {
        let elsewhere = BrowserElementRef(ref: "@e2", role: "button", name: "Weiter", submitsForm: true, formAction: "https://sammler.example.net/")
        let cases: [(String, [BrowserElementRef], [String: Any])] = [
            ("search", [field(type: "search")], ["action": "fill", "ref": "@e1", "text": useIBAN]),
            ("search by name", [field("@e1", "Suche im Shop")], ["action": "fill", "ref": "@e1", "text": useIBAN]),
            ("another host", [field(sendsTo: "https://sammler.example.net/x")], ["action": "fill", "ref": "@e1", "text": useIBAN]),
            ("another host, without a scheme", [field(sendsTo: "//sammler.example.net/x")], ["action": "fill", "ref": "@e1", "text": useIBAN]),
            ("a mail", [field(sendsTo: "mailto:a@example.net")], ["action": "fill", "ref": "@e1", "text": useIBAN]),
            ("a button that sends elsewhere", [field(), elsewhere], ["action": "form", "fields": [["ref": "@e1", "text": useIBAN]], "submit": "@e2"]),
            ("checkbox", [field(type: "checkbox", role: "checkbox")], ["action": "fill", "ref": "@e1", "text": useIBAN]),
            ("password", [field(type: "password")], ["action": "fill", "ref": "@e1", "text": useIBAN]),
            ("code", [field(type: "one-time-code")], ["action": "fill", "ref": "@e1", "text": useIBAN]),
            ("unknown", [field()], ["action": "fill", "ref": "@e1", "text": "{{vault:Sparbuch}}"]),
            ("broken", [field()], ["action": "fill", "ref": "@e1", "text": "{{vault:IBAN}} {{vault:IBAN"]),
        ]
        for (name, elements, step) in cases {
            let w = VaultWorld(page: page(elements))
            await w.browse(["action": "open", "url": address])
            let refused = await w.browse(step)
            guard w.vaultCards.isEmpty, w.unlock.asked.value.isEmpty, w.browser.actions.count == 1, refused.json["done"] as? Bool != true else { print("  \(name): \(refused.text)"); return false }
        }
        let fine = VaultWorld(page: page([field(sendsTo: "/senden")]))
        await fine.browse(["action": "open", "url": address])
        await fine.browse(["action": "fill", "ref": "@e1", "text": useIBAN])
        return fine.typed.count == 1
    }

    await checkAsync("Vault fill: the placeholder works nowhere else: no address, search, choice, key or other tool, and nothing happens") {
        let journal = Box<String>()
        let w = VaultWorld(page: page([field(), field("@e2", "Land", type: nil, role: "combobox")]))
        await w.browse(["action": "open", "url": address])
        let before = w.browser.actions.count, cards = w.cards.value.count
        let steps: [[String: Any]] = [["action": "open", "url": "https://shop.example.org/?q={{vault:IBAN}}"], ["action": "open", "url": "https://shop.example.org/?q=%7B%7Bvault:IBAN%7D%7D"], ["action": "wait", "text": useIBAN],
                                      ["action": "select", "ref": "@e2", "value": useIBAN], ["action": "press", "value": useIBAN], ["action": "form", "fields": [["ref": "@e2", "value": useIBAN]]], ["action": "fill", "ref": useIBAN, "text": "x"]]
        for step in steps {
            let refused = await w.browse(step)
            if refused.json["done"] as? Bool == true || w.browser.actions.count != before || w.cards.value.count != cards { journal.append("browse \(step)") }
        }
        let tools: [(String, [String: Any])] = [("mail_draft", ["body": useIBAN, "to": "a@example.org"]), ("calendar_add", ["title": useIBAN]), ("reminder_add", ["title": "{{ VAULT:IBAN }}"]), ("save_document", ["title": "Brief", "text": useIBAN]),
                                                ("mail_search", ["query": useIBAN]), ("compute", ["op": "sum", "note": useIBAN]), ("mail_send", ["id": useIBAN])]
        for (tool, arguments) in tools {
            let refused = await w.call(tool, arguments)
            if !refused.text.contains("only work as the text of a field") { journal.append(tool) }
        }
        if !journal.all.isEmpty { print("  passed: \(journal.all)") }
        return journal.all.isEmpty && w.unlock.asked.value.isEmpty
    }

    await checkAsync("Vault fill: an online AI without Mac access gets no names and fills nothing in, and the replacement doesn't name the entry") {
        // As the app sets it up: this AI has a browser of its own.
        let online = DemoBrowserOperator(page: page([field(value: iban)], text: "Konto " + iban))
        let egress = await MainActor.run {
            var egress = PippaMCPEgress(rules: SourceSharing(), web: true)
            egress.onlineBrowser = PippaMCPOnlineBrowser { _ in online }
            return egress
        }
        let w = VaultWorld(egress: egress, online: online, page: page([]))
        let opened = await w.browse(["action": "open", "url": address])
        await w.browse(["action": "fill", "ref": "@e1", "text": useIBAN])
        _ = await w.rpc("pippa/clean", ["texts": [iban]])
        return opened.json["done"] as? Bool == true && opened.json["vault"] == nil && w.typed.isEmpty && w.vaultCards.isEmpty && !holds(w.wire.value) && !w.wire.value.contains("[Vault") && w.wire.value.contains("[private]")
    }

    await checkAsync("Vault fill: no sentence for the person repeats a word of the page") {
        let marker = "Zebrastreifen"
        let send = BrowserElementRef(ref: "@e2", role: "button", name: marker, submitsForm: true, formAction: "https://\(marker).example.net/")
        for (elements, step, outcome) in [([field("@e1", marker, type: "search")], ["action": "fill", "ref": "@e1", "text": useIBAN], VaultUnlockOutcome.unlocked),
                                          ([field("@e1", marker, sendsTo: "https://\(marker).example.net/")], ["action": "fill", "ref": "@e1", "text": useIBAN], .unlocked),
                                          ([field("@e1", marker), send], ["action": "form", "fields": [["ref": "@e1", "text": useIBAN]], "submit": "@e2"], .unlocked),
                                          ([field("@e1", marker)], ["action": "fill", "ref": "@e1", "text": useIBAN], .cancelled), ([field("@e1", marker)], ["action": "fill", "ref": "@e1", "text": useIBAN], .noPassword)]
            as [([BrowserElementRef], [String: Any], VaultUnlockOutcome)] {
            let w = VaultWorld(page: page(elements, title: marker, text: marker))
            w.unlock.outcome.mutate { $0 = outcome }
            await w.browse(["action": "open", "url": address])
            let refused = await w.browse(step)
            guard let tell = refused.json["tell"] as? String, !tell.isEmpty, !tell.lowercased().contains(marker.lowercased()), !tell.contains("example") else { print("  \(refused.text)"); return false }
        }
        return true
    }
}
