import Foundation

/// What an entry of the Vault is. The kind decides how a value is checked, stored, shown and masked; the AI sees only
/// the entry's label.
public enum VaultKind: String, Sendable, CaseIterable, Codable, Identifiable {
    case name, address, birthday, phone, email, iban, card, insuranceNumber, idNumber, customerNumber, other

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .name: L("Name", table: "Vault")
        case .address: L("Address", table: "Vault")
        case .birthday: L("Birthday", table: "Vault")
        case .phone: L("Phone number", table: "Vault")
        case .email: L("Email address", table: "Vault")
        case .iban: L("IBAN", table: "Vault")
        case .card: L("Card number", table: "Vault")
        case .insuranceNumber: L("Insurance number", table: "Vault")
        case .customerNumber: L("Customer number", table: "Vault")
        case .idNumber: L("ID, passport or tax number", table: "Vault")
        case .other: L("Something else", table: "Vault")
        }
    }

    /// The label a new entry starts with; a free entry has no good one.
    public var suggestedLabel: String { self == .other ? "" : title }

    /// Whether the filter takes the value out: numbers that identify or pay, and every other entry with nine or more letters
    /// and digits, one of them a digit. The rest an AI may read once a website shows it.
    func isFiltered(_ value: String) -> Bool {
        switch self {
        case .iban, .card, .insuranceNumber, .idNumber: return true
        case .name, .address, .birthday: return false
        case .phone, .email, .customerNumber, .other: return VaultFilter.plain(value).count >= 9 && value.contains(where: \.isNumber)
        }
    }

    /// Whether the texts may say that an AI doesn't get to read it in full on a website. Not for an email address, which can be
    /// written with "at", and not for a short number that is long only with the words kept beside it.
    public func isKeptFromAI(_ value: String) -> Bool { self != .email && isFiltered(value) && !numbers(in: value).isEmpty }

    /// The value as others may write it: without words ("Kd.-Nr."), a phone number without country code and leading zero.
    func numbers(in value: String) -> [String] {
        switch self {
        case .iban, .card: return [value]
        case .name, .address, .birthday, .email: return []
        case .phone: return [Self.national(value)].filter { $0.count >= 7 }
        case .insuranceNumber, .idNumber, .customerNumber, .other:
            var parts = [""]
            for token in value.split(whereSeparator: \.isWhitespace) {
                let isWord = !token.contains(where: \.isNumber) && token.count(where: \.isLetter) >= (token.contains(where: \.isLowercase) ? 2 : 3)
                if isWord { parts.append("") } else {
                    parts[parts.count - 1] += " " + token.replacingOccurrences(of: #"^[\p{L}.\-]*\p{L}[.:#]+(?=.*[0-9])"#, with: "", options: .regularExpression)
                }
            }
            let least = self == .insuranceNumber || self == .idNumber ? 8 : 9
            return parts.filter { VaultFilter.plain($0).count >= least && $0.contains(where: \.isNumber) }
        }
    }

    /// The digits every notation of a phone number has in common.
    private static func national(_ value: String) -> String {
        var digits = Substring(value.compactMap(\.wholeNumberValue).map(String.init).joined())
        if value.contains("+") || digits.hasPrefix("00") {
            digits = digits.drop { $0 == "0" }
            let two = [20, 27, 36, 39, 98, 81, 82, 84, 86], start = Int(digits.prefix(2)) ?? 0
            let isTwo = two.contains(start) || [30...34, 40...41, 43...49, 51...58, 60...66, 90...95].contains { $0.contains(start) }
            digits = digits.dropFirst("17".contains(digits.first ?? "0") ? 1 : isTwo ? 2 : 3)
        }
        return String(digits.drop { $0 == "0" })
    }

    /// The value as the Vault keeps it, or why it can't be one.
    func canonical(_ raw: String) throws -> String {
        let lines = raw.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let text = lines.joined(separator: "\n")
        guard !text.isEmpty else { throw VaultProblem.emptyValue }
        guard text.count <= VaultEntry.maxValue else { throw VaultProblem.valueTooLong }
        switch self {
        case .iban: return try IBAN.canonical(text)
        case .phone:
            let digits = text.filter(\.isNumber).count
            guard digits >= 6, text.allSatisfy({ $0.isNumber || " +()/-.\u{00A0}".contains($0) }) else { throw VaultProblem.invalidPhone }
        case .email:
            let parts = text.split(separator: "@", omittingEmptySubsequences: false)
            guard parts.count == 2, !parts[0].isEmpty, parts[1].contains("."), !parts[1].hasPrefix("."), !parts[1].hasSuffix("."),
                  !text.contains(where: \.isWhitespace) else { throw VaultProblem.invalidEmail }
        case .card:
            let digits = text.filter { $0.isASCII && $0.isNumber }
            guard (12...19).contains(digits.count), text.allSatisfy({ $0.isNumber || " -\u{00A0}".contains($0) }), Self.isCard(digits) else { throw VaultProblem.invalidCard }
            return digits
        case .insuranceNumber, .idNumber:
            // A page could simply list every shorter number and see which one is taken out.
            guard !numbers(in: text).isEmpty else { throw VaultProblem.valueTooShort }
        case .name, .address, .birthday, .customerNumber, .other: break
        }
        return text
    }

    /// The check digit of a card number (Luhn).
    private static func isCard(_ digits: String) -> Bool {
        digits.reversed().compactMap(\.wholeNumberValue).enumerated().reduce(0) { sum, next in
            sum + (next.offset.isMultiple(of: 2) ? next.element : next.element * 2 / 10 + next.element * 2 % 10)
        } % 10 == 0
    }

    /// The value for the person's eyes: an IBAN or a card number in groups of four.
    public func display(_ value: String) -> String {
        guard self == .iban || self == .card else { return value }
        return stride(from: 0, to: value.count, by: 4).map { String(value.dropFirst($0).prefix(4)) }.joined(separator: " ")
    }

    /// Enough to recognize the entry on the card, never enough to use it: the last digits of a long number, the first
    /// letters of words.
    public func masked(_ value: String) -> String {
        if isKeptFromAI(value) || value.allSatisfy({ !$0.isLetter }) {
            let plain = value.filter { $0.isNumber || $0.isLetter }
            return "••••" + (plain.count >= 9 ? " " + plain.suffix(4) : "")
        }
        return value.split(whereSeparator: \.isWhitespace).map { word in word.first.map { $0.isLetter ? "\($0)•••" : "••" } ?? "" }.joined(separator: " ")
    }
}

/// ISO 13616: length per country where it is known, and the check digits.
enum IBAN {
    static let lengths: [String: Int] = [
        "DE": 22, "AT": 20, "CH": 21, "LI": 21, "LU": 20, "NL": 18, "BE": 16, "FR": 27, "IT": 27, "ES": 24, "PT": 25, "PL": 28,
        "CZ": 24, "SK": 24, "HU": 28, "SI": 19, "HR": 21, "DK": 18, "SE": 24, "NO": 15, "FI": 18, "IE": 22, "GB": 22, "GR": 27,
        "RO": 24, "BG": 22, "EE": 20, "LV": 21, "LT": 20, "MT": 31, "CY": 28, "TR": 26,
    ]

    static func canonical(_ text: String) throws -> String {
        let compact = text.uppercased().filter { !$0.isWhitespace && $0 != "-" }
        guard compact.range(of: "^[A-Z]{2}[0-9]{2}[A-Z0-9]{11,30}$", options: .regularExpression) != nil else { throw VaultProblem.incompleteIBAN(nil) }
        if let expected = lengths[String(compact.prefix(2))], compact.count != expected { throw VaultProblem.incompleteIBAN(expected) }
        guard checksum(compact) == 1 else { throw VaultProblem.wrongIBAN }
        return compact
    }

    /// The number after moving the first four characters to the end, letters as 10…35, modulo 97. A valid IBAN gives 1.
    static func checksum(_ compact: String) -> Int {
        (compact.dropFirst(4) + compact.prefix(4)).reduce(0) { rest, character in
            guard let value = Int(String(character), radix: 36) else { return -1 }
            return (rest * (value > 9 ? 100 : 10) + value) % 97
        }
    }
}

/// Why the Vault did not take an entry, in words for the person.
public enum VaultProblem: LocalizedError, Sendable, Equatable {
    case emptyLabel, labelTooLong, labelCharacters, labelTaken, labelHoldsNumber
    case emptyValue, valueTooShort, valueTooLong, invalidPhone, invalidEmail, invalidCard
    /// The number of characters its country uses, when known.
    case incompleteIBAN(Int?)
    case wrongIBAN
    case gone, storage

    public var errorDescription: String? {
        switch self {
        case .emptyLabel: L("Give the entry a name. The AI sees this name.", table: "Vault")
        case .labelTooLong: L("Please choose a shorter name, up to 40 characters.", table: "Vault")
        case .labelCharacters: L("Please use a name without brackets, quotes or backslashes.", table: "Vault")
        case .labelTaken: L("There’s already an entry with this name.", table: "Vault")
        case .labelHoldsNumber: L("Leave numbers and your entry out of the name: the AI sees the name.", table: "Vault")
        case .emptyValue: L("Enter what Pippa should keep.", table: "Vault")
        case .valueTooShort: L("Too short for this kind of number. Choose “Something else” to keep it anyway; the AI may read it once a website shows it.", table: "Vault")
        case .valueTooLong: L("That’s too long. An entry holds up to 500 characters.", table: "Vault")
        case .invalidPhone: L("That doesn’t look like a phone number.", table: "Vault")
        case .invalidCard: L("That doesn’t look like a card number. Please check it for typos.", table: "Vault")
        case .invalidEmail: L("That doesn’t look like an email address.", table: "Vault")
        case .incompleteIBAN(let length?): L("This IBAN isn’t complete. One from this country has %lld characters.", table: "Vault", length)
        case .incompleteIBAN(nil): L("That doesn’t look like an IBAN.", table: "Vault")
        case .wrongIBAN: L("There’s a typo in this IBAN: its check digits don’t match.", table: "Vault")
        case .gone: L("This entry is no longer there.", table: "Vault")
        case .storage: L("The Keychain didn’t answer. Please try again.", table: "Vault")
        }
    }
}
