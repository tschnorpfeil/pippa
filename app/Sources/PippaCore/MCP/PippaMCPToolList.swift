import Foundation

extension PippaMCPTools {
    // MARK: Tools

    /// Short descriptions: every word costs prompt time with the local model. Schemas declare fields and types;
    /// values and unknown arguments are checked here (`ToolInput`, each tool), with an error the model can act on.
    public static func toolList() -> [[String: Any]] {
        func tool(_ name: String, _ title: String, _ description: String, _ properties: [String: Any] = [:], required: [String] = []) -> [String: Any] {
            var schema: [String: Any] = ["type": "object", "properties": properties, "additionalProperties": false]
            if !required.isEmpty { schema["required"] = required }
            return ["name": name, "title": title, "description": description, "inputSchema": schema,
                    "annotations": PippaActionClasses.annotations(name, title: title)]
        }
        let string: [String: Any] = ["type": "string"], integer: [String: Any] = ["type": "integer"]
        // Closed enums already restrict their value types; repeating type adds no validation.
        let readers: [[String: Any]] = [
            tool("calendar_read", "Kalender lesen",
                 "next_days=days; dates=start/end YYYY-MM-DD ≤31d.",
                 ["period": ["enum": ["today", "tomorrow", "rest_of_week", "next_week", "weekend", "next_days", "dates"]],
                  "days": integer, "start": string, "end": string], required: ["period"]),
            tool("reminders_read", "Erinnerungen lesen",
                 "Open; days=due in N (1=today).", ["days": integer]),
            tool("mail_search", "Mail suchen",
                 "Newest first. query=subject/sender; unanswered=waits for my reply; limit≤100.",
                 ["query": string, "unread": ["type": "boolean"], "read_status": ["enum": MailReadStatus.allCases.map(\.rawValue)],
                  "mailbox": ["enum": MailBoxKind.allCases.map(\.rawValue)], "limit": integer, "account": string, "cursor": string]),
            tool("mail_read", "Mail öffnen",
                 "Inbox mail via mail_ref (or message_id / subject+from). Saves attachments for read_document.",
                 ["mail_ref": string, "message_id": string, "subject": string, "from": string]),
            tool("mail_folders", "Mail-Ordner",
                 "Folders per account: path, count.", ["account": string]),
            tool("photos_search", "Fotos suchen",
                 "query=one word; omit=newest; days=last N (no query).",
                 ["query": string, "days": integer, "limit": integer]),
            // The message names the app ([Im Vordergrund: …], FrontApp.label); a question that points at it already brings
            // the content (FrontQuestion), this call is for the rest. Safari tabs can also be listed or read by index.
            tool("front_read", "Geöffnetes lesen",
                 "Front app; Safari: tabs=true lists, window_index+tab_index reads.",
                 ["tabs": ["type": "boolean"], "window_index": integer, "tab_index": integer]),
        ]
        return readers + PippaMCPNotesTool.toolList() + PippaMCPContactsTool.toolList() + PippaMCPComputeTool.toolList()
            + PippaMCPTurnTools.toolList() + PippaMCPWriteTools.toolList() + PippaMCPFilePreparation.toolList()
            + PippaMCPSaveDocument.toolList()
            + PippaMCPBrowserTool.toolList() + PippaMCPMailSend.toolList()

    }

    /// Each reader accepts only its own declared fields and types. An invalid optional filter must never become
    /// an omitted filter: `photos_search(query: 123)` must not fall through to reading the newest pictures.
    struct ToolInput: Sendable {
        var period: String?, start: String?, end: String?, query: String?, subject: String?, from: String?, messageID: String?
        var account: String?, cursor: String?, mailRef: String?, readStatus: String?, mailbox: String?
        var days: Int?, limit: Int?, windowIndex: Int?, tabIndex: Int?
        var unread: Bool?, tabs: Bool?
        var unknown: [String]
        static let allowed: [String: Set<String>] = [
            "calendar_read": ["period", "days", "start", "end"],
            "reminders_read": ["days"],
            "mail_search": ["query", "unread", "read_status", "mailbox", "limit", "account", "cursor"],
            "mail_read": ["subject", "from", "message_id", "mail_ref"],
            "mail_folders": ["account"],
            "photos_search": ["query", "days", "limit"],
            "front_read": ["tabs", "window_index", "tab_index"],
        ]

        init(_ tool: String, _ raw: [String: Any]) {
            func int(_ key: String) -> Int? {
                guard let n = raw[key] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
                return Int(exactly: n.doubleValue)
            }
            period = raw["period"] as? String; start = raw["start"] as? String; end = raw["end"] as? String
            query = raw["query"] as? String; days = int("days"); limit = int("limit")
            windowIndex = int("window_index"); tabIndex = int("tab_index")
            subject = raw["subject"] as? String; from = raw["from"] as? String; messageID = raw["message_id"] as? String
            account = raw["account"] as? String; cursor = raw["cursor"] as? String; mailRef = raw["mail_ref"] as? String
            readStatus = raw["read_status"] as? String; mailbox = raw["mailbox"] as? String
            func bool(_ key: String) -> Bool? {
                guard let n = raw[key] as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return nil }
                return n.boolValue
            }
            unread = bool("unread"); tabs = bool("tabs")
            let allowed = Self.allowed[tool] ?? []
            unknown = raw.keys.filter { key in
                guard allowed.contains(key) else { return true }
                if key == "days" || key == "limit" || key == "window_index" || key == "tab_index" { return int(key) == nil }
                if key == "unread" || key == "tabs" { return bool(key) == nil }
                // Optional means omitted, not null, a boolean, an array, or another scalar type.
                return !(raw[key] is String)
            }.sorted()
        }
    }
}
