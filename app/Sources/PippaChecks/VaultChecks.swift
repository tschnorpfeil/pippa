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
        host.confirmBrowser = { [cards, yes, whileAsking] action, title, message, _ in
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
            ("tags", groups("</b><b>")), ("tags with attributes", groups("</span><span class=\"x\" data-n=\"17\">")), ("an address in an address", "https://a.example/?next=" + groups("%2520")), ("four times", groups("%25252520")), ("HTML in HTML", iban.unicodeScalars.map { "&amp;#\($0.value);" }.joined()), ("words around it", "Konto\(iban)Ende"), ("a field", "\"iban\":\"\(iban)\""),
        ]
        let missed = forms.filter { form in
            let text = vault.cleanPage(["Vor " + form.1 + " nach"])[0]
            return holds(text) || text.contains("0130") || !text.contains("[private]") || !text.hasPrefix("Vor ") || !text.hasSuffix(" nach")
        }
        if !missed.isEmpty { print("  missed: \(missed.map(\.0).joined(separator: ", "))") }
        return missed.isEmpty
    }

    check("Vault filter: nothing partial is touched, and what is not a number of the Vault stays word for word") {
        let vault = Vault(store: MemoryVaultStore(), unlock: NothingToUnlock())
        try filled(vault)
        let kept = ["endet auf 3000", "DE89 3704 0044 0532 0130", "DE89 1203 0000 0000 2020 51", "DE89 **** **** **** **** 00", "4111 2222 1111 1111", "Erika Beispiel", "K-4711",
                    "Umsatz 1.234,56 € \u{200B}am 24.12.2026 👩‍👩‍👧 a\u{0301} \r\n<b>x</b> %20 &amp; \\u00e4", ""]
        return kept.allSatisfy { Array(vault.cleanPage([$0])[0].unicodeScalars) == Array($0.unicodeScalars) }
    }

    check("Vault filter: twice in a text, two numbers side by side, and one spread over several texts") {
        let vault = Vault(store: MemoryVaultStore(), unlock: NothingToUnlock())
        try filled(vault)
        let both = vault.cleanPage(["\(iban) \(ibanInGroups), \(card)"]), spread = vault.cleanPage(["Konto DE89 3704", "0044 0532", "0130 00 Ende"])
        return both == ["[private] [private], [private]"] && spread == ["Konto [private]", "", " Ende"] && vault.cleanPage(["a", "b"]) == ["a", "b"]
    }

    // Four times the text may take about four times as long. How long in seconds says more about what else this Mac is doing.
    check("Vault filter: the time a page takes grows with its length and not faster") {
        let vault = Vault(store: MemoryVaultStore(), unlock: NothingToUnlock())
        try filled(vault)
        func time(_ lines: Int) -> Duration? {
            let text = String(repeating: "Zeile mit 4111 und DE89 %20 &nbsp; <b>Wort</b> ", count: lines) + iban
            let start = ContinuousClock.now
            guard vault.cleanPage([text])[0].hasSuffix("[private]") else { return nil }
            return ContinuousClock.now - start
        }
        // The best of a few tries: a pause of the Mac in the middle of one is no growth.
        guard let short = (0..<3).compactMap({ _ in time(2_500) }).min(), let long = (0..<2).compactMap({ _ in time(10_000) }).min() else { return false }
        if long > short * 10 { print("  \(short) → \(long)") }
        return long <= short * 10
    }

    await checkAsync("Vault filter: while the Keychain doesn't answer, pages are read without long numbers, nothing is filled in, and no answer stops") {
        for store in [SilentStore(), SilentStore(lists: true)] {
            let numbers = [iban, ibanInGroups, card, "4111-1111-1111-1111", "+49 170 1234567", "217/5950/0021", "L01X00T47", "A123456780", "GB82WEST12345698765432"]
            let w = VaultWorld(store: store, isFilled: false, page: page([field(value: ibanInGroups)], text: numbers.joined(separator: " Text ") + " Am 24.12.2026 kostet es 1.234,56 Euro, Seite 3."))
            let opened = await w.browse(["action": "open", "url": address])
            let refused = await w.browse(["action": "fill", "ref": "@e1", "text": useIBAN])
            let after = await w.browse(["action": "fill", "ref": "@e1", "text": "Guten Tag"])
            let text = opened.data["text"] as? String ?? ""
            guard opened.json["done"] as? Bool == true, after.json["done"] as? Bool == true, numbers.allSatisfy({ !holds(w.wire.value, $0) }), text.hasSuffix(" Am 24.12.2026 kostet es 1.234,56 Euro, Seite 3."),
                  refused.json["status"] as? String == "unavailable", w.vaultCards.isEmpty, w.typed.isEmpty, w.unlock.asked.value.isEmpty else { print("  \(opened.text)\n  \(refused.text)"); return false }
        }
        return true
    }

    // MARK: Entries

    check("Vault entries: IBAN, card and ID numbers are checked, and which entries an AI may read follows the one rule") {
        let vault = Vault(store: MemoryVaultStore(), unlock: NothingToUnlock())
        func problem(_ kind: VaultKind, _ value: String) -> VaultProblem? {
            do { try vault.save(label: "Probe", kind: kind, value: value); return .storage } catch { return error as? VaultProblem }
        }
        guard problem(.iban, "DE89 3704 0044 0532 0130 01") == .wrongIBAN, problem(.idNumber, "1234 567") == .valueTooShort, problem(.iban, "DE89 3704") == .incompleteIBAN(nil), problem(.iban, "DE89 3704 0044 0532 0130 0") == .incompleteIBAN(22),
              problem(.card, "4111 1111 1111 1112") == .invalidCard, problem(.idNumber, "12345") == .valueTooShort, problem(.email, "erika") == .invalidEmail,
              problem(.phone, "abc") == .invalidPhone, problem(.other, "  \n ") == .emptyValue, problem(.other, String(repeating: "a", count: 501)) == .valueTooLong,
              try vault.entries().isEmpty else { return false }
        let kept: [(VaultKind, String)] = [(.iban, iban), (.card, card), (.insuranceNumber, "A123456780"), (.idNumber, "L01X00T47"), (.other, "12345-6789"), (.customerNumber, "123456789"), (.phone, "+49 170 1234567")]
        let read: [(VaultKind, String)] = [(.name, "Erika Beispiel 1234567890"), (.address, "Musterweg 12, 12345 Musterstadt"), (.birthday, "1.2.1980"), (.customerNumber, "12345678"), (.other, "abcdefghijkl"), (.email, "erika@example.org")]
        return kept.allSatisfy { $0.0.isKeptFromAI($0.1) } && !read.contains { $0.0.isKeptFromAI($0.1) }
    }

    check("Vault entries: an entry holds one thing. A word, a date or a second number beside the number is refused, and so is a long number in a text") {
        let refused: [(VaultKind, String)] = [
            (.idNumber, "L01X00T47 31.12.2030"), (.idNumber, "L01X00T47 (31.12.2030)"), (.idNumber, "L01X00T47\n12/30"), (.idNumber, "12 345 678 901 (Steuer-ID)"), (.idNumber, "12 345 678 901 12/30"), (.idNumber, "Steuernummer 217/5950/0021"),
            (.insuranceNumber, "12345678 AOK Berlin Nord"), (.insuranceNumber, "12345678 AOK"), (.insuranceNumber, "12345678, 1"),
            (.customerNumber, "1234567890 / 9876543210"), (.customerNumber, "1234567890/9876543210"), (.customerNumber, "1234567890, 9876543210"), (.customerNumber, "KdNr1234567890"), (.customerNumber, "Kd.-Nr. 1234567890"), (.customerNumber, "DE 123456789"),
            (.customerNumber, "Musterverein"), (.phone, "0170 1234567 / 0171 7654321"), (.card, "4111 1111 1111 1111 12/30"), (.card, "4111111111111111 123"), (.iban, ibanInGroups + " Erika"),
            (.other, "Vertrag 12345-6789"), (.other, "Mitglied L01X00T47"), (.other, "Konto " + ibanInGroups), (.other, "1234567890 9876543210"),
        ]
        let kept: [(VaultKind, String)] = [
            (.idNumber, "L01X00T47"), (.idNumber, "217/5950/0021"), (.idNumber, "12 345 678 901"), (.insuranceNumber, "12 345678 M 012"), (.insuranceNumber, "65 170839 J 003"), (.insuranceNumber, "A123\u{200B}456780"),
            (.customerNumber, "SW-4711-20931"), (.customerNumber, "ABC123456789"), (.customerNumber, "K-4711"), (.customerNumber, "1234567890-01"), (.phone, "+49 (0)170 1234567"), (.phone, "0049 170 12345678"), (.card, "4111-1111-1111-1111"),
            (.other, "12345-6789"), (.other, ibanInGroups), (.other, "XK4F-ABCD-1234-EFGH"), (.other, "Vertrag 123, Kachel 4"), (.other, "Schlüssel beim Nachbarn"), (.address, "Musterweg 12\n12345 Musterstadt"),
        ]
        func problem(_ kind: VaultKind, _ value: String) -> VaultProblem? {
            let vault = Vault(store: MemoryVaultStore(), unlock: NothingToUnlock())
            do { try vault.save(label: "Probe", kind: kind, value: value); return nil } catch { return error as? VaultProblem }
        }
        let wrong = refused.filter { problem($0.0, $0.1) != .moreThanTheNumber } + kept.filter { problem($0.0, $0.1) != nil }
        wrong.forEach { print("  \($0.0) “\($0.1)”: \(problem($0.0, $0.1).map { "\($0)" } ?? "kept")") }
        return wrong.isEmpty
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
        func shows(_ text: String) -> Bool { vault.cleanPage([text]) == [text] }
        guard !shows(iban) else { return false }
        try vault.save(entry.id, label: "Sparbuch", kind: .iban, value: "GB82 WEST 1234 5698 7654 32")
        guard shows(iban), !shows("GB82WEST12345698765432") else { return false }
        try vault.delete(entry.id)
        return try shows("GB82WEST12345698765432") && vault.entries().isEmpty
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

    await checkAsync("Vault notations: a phone number with and without country code, and a number however it is parted") {
        let phones = ["0170 1234567", "+49 170 1234567", "0049 170 1234567", "+49 (0)170 1234567", "49170/1234567"]
        for saved in phones.prefix(4) {
            let seen = await shown(phones) { try $0.save(label: "Handy", kind: .phone, value: saved) }
            guard seen.count == phones.count, seen.allSatisfy({ !holds($0, "1234567") }) else { print("  \(saved): \(seen)"); return false }
        }
        let numbers: [(String, VaultKind, String)] = [("SW-4711-20931", .other, "SW 4711 20931"), ("217/5950/0021", .idNumber, "217 5950 0021"), ("L01X00T47", .idNumber, "l01x 00t47"), ("12 345678 M 012", .insuranceNumber, "12345678M012")]
        for (saved, kind, there) in numbers {
            let seen = await shown(["Nr. \(there) Ende"]) { try $0.save(label: "Eintrag", kind: kind, value: saved) }
            guard seen == ["Nr. [private] Ende"], kind.isKeptFromAI(saved) else { print("  \(saved): \(seen)"); return false }
        }
        return true
    }

    check("Vault notations: the card promises nothing where a website can write an entry differently") {
        !VaultKind.other.isKeptFromAI("Vertrag 123") && !VaultKind.customerNumber.isKeptFromAI("K-4711") && !VaultKind.email.isKeptFromAI("erika1980@example.org")
            && VaultKind.other.isKeptFromAI("12345-6789") && VaultKind.phone.isKeptFromAI("0170 1234567")
    }

    // MARK: Every road out of a page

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
            && !holds(w.wire.value) && !holds(w.wire.value, card)
    }

    await checkAsync("Vault roads: letters and files are read as they are, and so is what other tools answer") {
        let w = VaultWorld(page: page([]))
        let folder = dir("vault-files"), pdf = folder.appendingPathComponent("Auszug \(iban).pdf"), table = folder.appendingPathComponent("umsaetze.csv")
        makePDF(["Kontoauszug\nIBAN \(ibanInGroups)\nSaldo 12,00 Euro"], at: pdf)
        write("Konto;Betrag\n\(iban);12,00\n", table)
        let letter = await w.call("read_document", ["path": pdf.path]), sheet = await w.call("read_document", ["path": table.path])
        return letter.text.contains(ibanInGroups) && letter.text.contains(iban) && sheet.text.contains(iban) && !w.wire.value.contains("[private]")
    }

    await checkAsync("Vault roads: after a filling, journal, log and notes have the name of the entry, not the value") {
        let folder = root.appendingPathComponent("vault-journal-" + UUID().uuidString), journal = try Executor(baseDirectory: folder)
        let w = VaultWorld(journal: journal, page: page([field("@e2", "Notiz")]))
        await w.browse(["action": "open", "url": address])
        await w.browse(["action": "fill", "ref": "@e2", "text": useIBAN])
        let rows = try await journal.runActions(run: w.turn.value.id)
        DiagnosticsLog.shared.flush()
        let log = (try? String(contentsOf: DiagnosticsLog.shared.fileURL, encoding: .utf8)) ?? ""
        // The database as it is on the disk, whatever column it might be in.
        let files = (try? FileManager.default.subpathsOfDirectory(atPath: folder.path)) ?? []
        let isInFiles = files.contains { ((try? Data(contentsOf: folder.appendingPathComponent($0))) ?? Data()).range(of: Data(iban.utf8)) != nil }
        return w.typed == [[iban]] && rows.count == 1 && rows[0].label.contains("IBAN") && !rows[0].label.contains("3000") && !files.isEmpty && !isInFiles
            && !holds("\(rows)") && !holds(log) && !holds(w.notes.value.joined())
    }

    await checkAsync("Vault roads: a file keeps its name for the person; the AI reads it without the number, and its path still opens it") {
        let name = "Auszug_\(iban).pdf", folder = dir("vault-downloads"), file = folder.appendingPathComponent(name)
        makePDF(["Kontoauszug\nSaldo 12,00 Euro"], at: file)
        let w = VaultWorld { url, id in
            var page = page([field()])(url, id)
            page.files = [BrowserFile(name: name, path: file.path, bytes: 1)]
            return page
        }
        let opened = await w.browse(["action": "open", "url": address]), told = (opened.data["files"] as? [[String: Any]])?.first
        let read = await w.call("read_document", ["path": told?["path"] as? String ?? ""])
        return BrowserDownloads.fileName(name, fallback: "Datei") == name && told?["name"] as? String == "Auszug_[private].pdf" && read.text.contains("Saldo 12,00 Euro")
            && read.data["name"] as? String == "Auszug_[private].pdf" && !holds(w.wire.value)
    }

    await checkAsync("Vault roads: a Keychain that doesn't answer changes nothing for the person: cards, notes, journal and file names stay") {
        let journal = try Executor(baseDirectory: root.appendingPathComponent("vault-silent-" + UUID().uuidString))
        let w = VaultWorld(store: SilentStore(), isFilled: false, journal: journal, page: page([BrowserElementRef(ref: "@e1", role: "button", name: "Vertrag 1234567890")]))
        await w.browse(["action": "open", "url": address])
        await w.browse(["action": "click", "ref": "@e1"])
        let rows = try await journal.runActions(run: w.turn.value.id)
        return w.cards.value.last?.message.contains("Vertrag 1234567890") == true && w.notes.value.last?.contains("Vertrag 1234567890") == true && rows.first?.label.contains("Vertrag 1234567890") == true
            && BrowserDownloads.fileName("Rechnung_2026122400.pdf", fallback: "Datei") == "Rechnung_2026122400.pdf" && !w.wire.value.contains("1234567890")
    }

    await checkAsync("Vault roads: a card shows a button as the page has it, also one with the number; what Pippa writes down doesn't") {
        let journal = try Executor(baseDirectory: root.appendingPathComponent("vault-card-" + UUID().uuidString)), long = "Überweisen von unserem gemeinsamen Haushaltskonto bei der Bank mit der IBAN " + ibanInGroups
        let w = VaultWorld(journal: journal, page: page([BrowserElementRef(ref: "@e1", role: "button", name: "Konto \(iban)"), BrowserElementRef(ref: "@e2", role: "button", name: long)]))
        await w.browse(["action": "open", "url": address])
        for ref in ["@e1", "@e2"] { await w.browse(["action": "click", "ref": ref]) }
        let rows = try await journal.runActions(run: w.turn.value.id), kept = rows.map(\.label).joined() + w.notes.value.joined()
        return rows.count == 2 && w.cards.value.contains { $0.message.contains(iban) } && !holds(kept) && !kept.contains("DE89") && !holds(w.wire.value)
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
        let sends = w.browser.actions.contains { if case .form(_, .some, _) = $0 { true } else { false } }
        return w.typed == [["Erika Beispiel", "IBAN: " + iban, "Miete"]] && w.unlock.asked.value.count == 1 && !sends && !message.contains("Weiter")
            && message.contains("E••• B•••") && !message.contains("Erika") && message.contains("Miete")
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
        // What is typed is what the card showed: changed, renamed, deleted, or another one under its name.
        let other = "GB82 WEST 1234 5698 7654 32", why = L("Nothing filled in: the entry was changed or deleted in the meantime.", table: "Vault")
        let changes: [@Sendable (Vault, VaultEntry) throws -> Void] = [
            { try $0.save($1.id, label: "IBAN", kind: .iban, value: other) }, { try $0.save($1.id, label: "Sparbuch", kind: .iban, value: iban) }, { try $0.delete($1.id) },
            { try $0.delete($1.id); try $0.save(label: "IBAN", kind: .iban, value: other) },
        ]
        for (index, change) in changes.enumerated() {
            for isCard in [true, false] {
                let w = VaultWorld(page: page([field()]))
                await w.browse(["action": "open", "url": address])
                let now: @Sendable () async -> Void = { [weak w] in if let vault = w?.vault, let entry = try? vault.entries().first(where: { $0.label == "IBAN" }) { try? change(vault, entry) } }
                if isCard { w.whileAsking.mutate { $0 = now } } else { w.unlock.whileAsking.mutate { $0 = now } }
                let refused = await w.browse(["action": "fill", "ref": "@e1", "text": useIBAN])
                guard w.typed.isEmpty, refused.json["tell"] as? String == why else { print("  \(index) \(isCard ? "card" : "unlock"): \(w.typed) \(refused.text)"); return false }
            }
        }
        return true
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
            ("unencrypted", [field(sendsTo: "http://shop.example.org/pay")], ["action": "fill", "ref": "@e1", "text": useIBAN]),
            ("a button that sends unencrypted", [field(), BrowserElementRef(ref: "@e2", role: "button", name: "Weiter", submitsForm: true, formAction: "http://shop.example.org/pay")], ["action": "form", "fields": [["ref": "@e1", "text": useIBAN]], "submit": "@e2"]),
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
        // Whatever white space or invisible sign is in it; and in a field it still works.
        for marker in ["{{\nvault:IBAN}}", "{{\tvault:IBAN}}", "{\n{vault:IBAN}}", "{ { vault : IBAN } }", "{{\u{00A0}vault\r\n:\nIBAN\n}\n}", "{{va\u{200B}ult:IBAN}}", "{\u{2060}{vault:IBAN}}"] {
            for (tool, arguments) in [("mail_draft", ["body": marker, "to": "a@example.org", "subject": "x"]), ("mail_draft", ["body": "x", marker: "x"]), ("save_document", ["title": "x", "rows": [["a", marker]]])] as [(String, [String: Any])] {
                let refused = await w.call(tool, arguments)
                if !refused.text.contains("only work as the text of a field") { journal.append("\(tool) \(marker.debugDescription)") }
            }
            let refused = await w.browse(["action": "wait", "text": marker])
            if !refused.text.contains("only work as the text of a field") { journal.append("wait \(marker.debugDescription)") }
        }
        for address in ["https://shop.example.org/?q=%7B%0A%7Bvault:IBAN%7D%7D", "https://shop.example.org/?q=%7B%7B%C2%A0vault:IBAN%7D%7D"] {
            let refused = await w.browse(["action": "open", "url": address])
            if !refused.text.contains("only work as the text of a field") { journal.append(address) }
        }
        let field = VaultWorld(page: page([field()]))
        await field.browse(["action": "open", "url": address])
        await field.browse(["action": "fill", "ref": "@e1", "text": "{\n{ vault :\n IBAN\n}\n}"])
        if field.typed != [[iban]] { journal.append("field \(field.typed)") }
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
