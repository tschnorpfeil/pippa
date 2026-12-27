import Foundation

/// `whatsapp_search`: reads the person's WhatsApp chats (WhatsApp/WhatsAppChats.swift). It exists only after they chose the
/// folder in Settings, and only for the AI on this Mac: never for an online AI, with or without Mac access, and never for a
/// routine.
public struct PippaMCPWhatsAppTool: Sendable {
    public static let name = "whatsapp_search"
    static let hits = 12, neighbors = 8

    let chats: WhatsAppChats
    var calendar: Calendar

    public static func toolList() -> [[String: Any]] {
        let string: [String: Any] = ["type": "string"]
        return [["name": name, "title": "WhatsApp",
                 "description": "Chats. query=words likely in the message, any counts; person=from/with; start/end=YYYY-MM-DD; id=what was said around it.",
                 "inputSchema": ["type": "object", "additionalProperties": false,
                                 "properties": ["query": string, "person": string, "start": string, "end": string, "id": string]],
                 "annotations": PippaActionClasses.annotations(name)]]
    }

    func call(_ raw: [String: Any]) async -> PippaMCPToolResult {
        let allowed: Set<String> = ["query", "person", "start", "end", "id"]
        let unknown = raw.filter { !allowed.contains($0.key) || !($0.value is String) }.keys.sorted()
        guard unknown.isEmpty else { return invalid("Unknown or invalid arguments: \(unknown.joined(separator: ", ")).") }
        func text(_ key: String) -> String? { (raw[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty }
        if let id = text("id") {
            guard text("query") == nil, text("person") == nil, text("start") == nil, text("end") == nil else { return invalid("Pass id alone.") }
            guard id.first == "w", let number = Int64(id.dropFirst()) else { return invalid("id must be an id from whatsapp_search.") }
            let chats = chats
            return await Self.guarded { try await Task.detached { try chats.around(number, neighbors: Self.neighbors) }.value } then: { around($0, id: number) }
        }
        let query = text("query"), person = text("person")
        let words = Self.words(query ?? "")
        guard query == nil || !words.isEmpty else { return invalid("query needs words of at least 2 letters.") }
        guard query != nil || person != nil || text("start") != nil else { return invalid("Pass query, person or start.") }
        var from: Date?, to: Date?
        if let start = text("start") { guard let day = day(start) else { return invalid("start must be YYYY-MM-DD.") }; from = day }
        if let end = text("end") {
            guard let day = day(end), let after = calendar.date(byAdding: .day, value: 1, to: day) else { return invalid("end must be YYYY-MM-DD.") }
            to = after
        }
        if let from, let to, from >= to { return invalid("start must not be after end.") }
        let chats = chats, range = (from, to)
        return await Self.guarded {
            try await Task.detached { try chats.search(words: words, person: person, from: range.0, to: range.1, limit: Self.hits) }.value
        } then: { found($0, query: query, words: words, person: person) }
    }

    private func found(_ found: WhatsAppChats.Found, query: String?, words: [String], person: String?) -> PippaMCPToolResult {
        guard found.knowsPerson else {
            return PippaMCPTools.bounded(source: Self.source, data: ["messages": [Any](), "total": 0, "person": person ?? "", "person_known": false],
                                         next: "No chat or group member has this name. Search once more without person, with words from the message, or ask how the person is saved in WhatsApp.")
        }
        var data: [String: Any] = ["messages": found.messages.map { entry($0, limit: 700, words: words) }, "shown": found.messages.count,
                                   "total": found.total, "truncated": found.total > found.messages.count]
        if let query { data["query"] = query }
        if let person { data["person"] = person }
        // People rarely name the thing they send: a recipe comes as ingredients.
        let other = "A message seldom names what it is. Search once more with 5 to 8 single words that would stand in it (a recipe: its ingredients; an address: street, number), the same person."
        let next = if query == nil {
            "The newest messages, newest first. For one topic pass query."
        } else if found.messages.isEmpty {
            "No message has any of these words. " + other + " Only then say that WhatsApp has nothing."
        } else {
            "Most matching words first (matched). Is the wanted thing really here? Then give it with who wrote it and when; id reads what was said around it. If not: " + other
        }
        return PippaMCPTools.bounded(source: Self.source, data: data, next: next)
    }

    private func around(_ messages: [WhatsAppChats.Message], id: Int64) -> PippaMCPToolResult {
        guard messages.contains(where: { $0.id == id }) else {
            return PippaMCPToolResult(text: PippaMCPTools.json(["read": false, "status": "not_found", "error": "No such message. Use an id from whatsapp_search."]), isError: true)
        }
        return PippaMCPTools.bounded(source: Self.source, data: ["chat": messages[0].chat, "messages": messages.map { entry($0, limit: $0.id == id ? 3000 : 240, words: []) }],
                                     next: "One stretch of the chat, oldest first. Say who wrote it and when.")
    }

    private func entry(_ message: WhatsAppChats.Message, limit: Int, words: [String]) -> [String: Any] {
        let text = PippaMCPTools.compact(message.text)
        var value: [String: Any] = ["id": "w\(message.id)", "chat": String(message.chat.prefix(80)), "from": message.sender.map { String($0.prefix(80)) } ?? "me",
                                    "date": PippaMCPTools.dateLabel(message.date, time: true, calendar: calendar)]
        if !text.isEmpty { value["text"] = text.count > limit ? String(text.prefix(limit)) + "…" : text }
        if text.count > limit { value["cut"] = true }
        if message.kind != .text { value["kind"] = message.kind.rawValue }
        if words.count > 1 { value["matched"] = message.matched }
        return value
    }

    static let source = "WhatsApp on this Mac"

    static func words(_ query: String) -> [String] {
        var seen = Set<String>()
        return Array(query.split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count >= 2 && seen.insert(WhatsAppChats.fold($0)).inserted }.prefix(12))
    }

    private func day(_ text: String) -> Date? {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard text.count == 10, parts.count == 3 else { return nil }
        let wanted = DateComponents(year: parts[0], month: parts[1], day: parts[2])
        guard let date = calendar.date(from: wanted), calendar.dateComponents([.year, .month, .day], from: date) == wanted else { return nil }
        return date
    }

    private static func guarded<T: Sendable>(_ read: () async throws -> T, then: (T) -> PippaMCPToolResult) async -> PippaMCPToolResult {
        do { return then(try await read()) } catch {
            let (status, tell) = switch error as? WhatsAppChats.Problem {
            case .noAccess: ("needs_access", L("Pippa can’t open your WhatsApp chats anymore. Turn WhatsApp off and on again in Pippa’s settings under Permissions.", table: "MCP"))
            case .changed: ("changed", L("WhatsApp now stores its chats in a way this version of Pippa can’t read.", table: "MCP"))
            case .busy, nil: ("failed", L("Pippa couldn’t read WhatsApp just now. Please try again.", table: "MCP"))
            }
            return PippaMCPToolResult(text: PippaMCPTools.json([
                "read": false, "status": status, "tell": tell,
                "next": "Nothing was read. Repeat the sentence in tell word for word. Never say there is no such message.",
            ]), isError: true)
        }
    }

    static func turnedOff() -> PippaMCPToolResult {
        PippaMCPToolResult(text: PippaMCPTools.json(["read": false, "status": "off", "tell": L("WhatsApp is turned off in Pippa’s settings.", table: "MCP"),
                                                     "next": "Nothing was read. Repeat the sentence in tell."]), isError: true)
    }

    private func invalid(_ why: String) -> PippaMCPToolResult {
        PippaMCPToolResult(text: PippaMCPTools.json(["read": false, "status": "invalid_arguments", "error": why]), isError: true)
    }
}

private extension String { var nonEmpty: String? { isEmpty ? nil : self } }
