import Foundation

extension PippaMCPTools {
    // MARK: Read receipt

    /// The receipt line for a call: from the call itself and Pippa's own result (subject, hit count),
    /// never from model text. Foreign content (subject, search term) only single-line and truncated.
    static func readNote(_ name: String, _ input: ToolInput, _ outcome: PippaMCPToolResult, calendar: Calendar) -> PippaMCPReadNote {
        let app: String = switch name {
        case "calendar_read": Integration.calendar.appName
        case "reminders_read": Integration.reminders.appName
        case "mail_selected", "mail_search", "mail_folders": Integration.mail.appName
        case "photos_search": PhotosLibrary.appName
        case "notes_read": NotesScript.appName
        case "contacts_search": ContactsStore.appName
        case PippaMCPWhatsAppTool.name: "WhatsApp"
        case "front_read": Self.frontAppName(outcome)
        default: ExcelScript.appName
        }
        guard !outcome.isError else {
            return PippaMCPReadNote(tool: name, read: false, line: L("Not read: %@", table: "MCP", app), permissionRepair: outcome.permissionRepair)
        }
        let data = ((try? JSONSerialization.jsonObject(with: Data(outcome.text.utf8))) as? [String: Any])?["data"] as? [String: Any] ?? [:]
        func short(_ text: String) -> String {
            let one = text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
            return one.count > 60 ? String(one.prefix(59)) + "…" : one
        }
        let line: String
        switch name {
        // One thing picked with @: its name.
        case "calendar_read" where input.id != nil:
            let events = (data["days"] as? [[String: Any]])?.first?["events"] as? [[String: Any]]
            line = L("Read %@: “%@”", table: "MCP", app, short(events?.first?["title"] as? String ?? ""))
        case "reminders_read" where input.id != nil:
            line = L("Read %@: “%@”", table: "MCP", app, short((data["reminders"] as? [[String: Any]])?.first?["title"] as? String ?? ""))
        case "calendar_read" where input.query != nil:
            line = L("Searched Calendar for “%@”: %lld found", table: "MCP", short(data["query"] as? String ?? input.query ?? ""), data["total"] as? Int ?? 0)
        case "calendar_read": line = L("Read Calendar: %@", table: "MCP", periodLabel(input, calendar: calendar))
        case "reminders_read":
            line = switch input.days {
            case nil: L("Read Reminders: open ones", table: "MCP")
            case 1?: L("Read Reminders: due today", table: "MCP")
            case let days?: L("Read Reminders: due in the next %lld days", table: "MCP", days)
            }
        case "mail_selected": line = L("Read Mail: “%@”", table: "MCP", short(data["subject"] as? String ?? ""))
        case "mail_search":
            let query = (data["query"] as? String) ?? "", total = data["total"] as? Int ?? 0
            line = switch (query.isEmpty, data["unread"] as? Bool == true) {
            case (false, _): L("Searched Mail for “%@”: %lld found", table: "MCP", short(query), total)
            case (true, true): L("Read Mail: %lld unread", table: "MCP", total)
            case (true, false): L("Read Mail: newest mails", table: "MCP")
            }
        case "mail_folders": line = L("Read Mail: folders", table: "MCP")
        case "photos_search":
            line = switch (data["query"] as? String, data["days"] as? Int) {
            case let (query?, _): L("Searched Photos for “%@”: %lld found", table: "MCP", short(query), data["total"] as? Int ?? 0)
            case (nil, 1?): L("Read Photos: pictures from today", table: "MCP")
            case let (nil, days?): L("Read Photos: pictures from the last %lld days", table: "MCP", days)
            case (nil, nil): L("Read Photos: newest pictures", table: "MCP")
            }
        case "notes_read":
            if let title = data["title"] as? String, !title.isEmpty {
                line = L("Read Notes: “%@”", table: "MCP", short(title))
            } else if let query = data["query"] as? String, !query.isEmpty {
                line = L("Searched Notes for “%@”: %lld found", table: "MCP", short(query), data["total"] as? Int ?? 0)
            } else {
                line = L("Read Notes: newest notes", table: "MCP")
            }
        case "contacts_search":
            let query = (data["query"] as? String) ?? ""
            line = L("Searched Contacts for “%@”: %lld found", table: "MCP", short(query), data["shown"] as? Int ?? 0)
        case PippaMCPWhatsAppTool.name:
            line = if let chat = data["chat"] as? String {
                L("Read WhatsApp: %@", table: "MCP", short(chat))
            } else if let query = data["query"] as? String {
                L("Searched WhatsApp for “%@”: %lld found", table: "MCP", short(query), data["total"] as? Int ?? 0)
            } else {
                L("Read WhatsApp: %@", table: "MCP", short(data["person"] as? String ?? L("newest messages", table: "MCP")))
            }
        case "front_read": line = L("Read %@: “%@”", table: "MCP", app, short(data["title"] as? String ?? ""))
        default: line = L("Read Excel: active sheet", table: "MCP")
        }
        // Identity of the mail read, from Pippa's own result (never from model text).
        let mail = name == "mail_selected" ? (data["messageID"] as? String).flatMap {
            MailReplySource(messageID: $0, replyTo: data["replyTo"] as? String, subject: data["subject"] as? String ?? "")
        } : nil
        return PippaMCPReadNote(tool: name, read: true, line: line, mail: mail, card: outcome.card, permissionRepair: outcome.permissionRepair)
    }

    /// `browse`: what happened in Pippa's browser panel, from the call and Pippa's own result. `detail` is the host or
    /// the element's name, never typed text.
    static func browseNote(action: String, detail: String, result: PippaMCPToolResult) -> PippaMCPReadNote {
        let json = (try? JSONSerialization.jsonObject(with: Data(result.text.utf8))) as? [String: Any] ?? [:]
        let done = !result.isError && (json["done"] as? Bool) == true
        let line: String
        if json["status"] as? String == "handoff_required" {
            line = L("Waiting for you in the browser: %@", table: "Tools", detail)
        } else if !done {
            line = L("Not done in the browser", table: "Tools")
        } else {
            line = switch action {
            case "click": L("Clicked in the browser: “%@”", table: "Tools", detail)
            case "fill": L("Typed in the browser: “%@”", table: "Tools", detail)
            case "select": L("Chose in the browser: “%@”", table: "Tools", detail)
            case "form": L("Filled in the browser: %@", table: "Tools", detail)
            case "press": L("Pressed %@ in the browser", table: "Tools", detail)
            case "close": L("Closed the browser", table: "Tools")
            default: L("Viewed in the browser: %@", table: "Tools", detail)
            }
        }
        return PippaMCPReadNote(tool: PippaMCPBrowserTool.name, read: done, line: line)
    }

    /// The chip's app name in a `front_read` result (beside the blocked answer, or under data); the app's own text never.
    static func frontAppName(_ outcome: PippaMCPToolResult) -> String {
        let json = (try? JSONSerialization.jsonObject(with: Data(outcome.text.utf8))) as? [String: Any] ?? [:]
        return json["app"] as? String ?? (json["data"] as? [String: Any])?["app"] as? String ?? L("the app in front", table: "MCP")
    }

    /// Time range in words, as the person meant it ("heute", "nächste Woche", "Do., 8. Okt. 2026 bis …").
    static func periodLabel(_ input: ToolInput, calendar: Calendar) -> String {
        switch input.period {
        case "today": return L("today", table: "MCP")
        case "tomorrow": return L("tomorrow", table: "MCP")
        case "rest_of_week": return L("rest of this week", table: "MCP")
        case "next_week": return L("next week", table: "MCP")
        case "weekend": return L("the weekend", table: "MCP")
        case "next_days": return L("next %lld days", table: "MCP", input.days ?? 1)
        default:
            let parser = DateFormatter()
            parser.calendar = calendar; parser.timeZone = calendar.timeZone
            parser.locale = Locale(identifier: "en_US_POSIX"); parser.dateFormat = "yyyy-MM-dd"
            let label = { (raw: String?) in raw.flatMap(parser.date(from:)).map { dateLabel($0, time: false, calendar: calendar) } ?? raw ?? "?" }
            return L("%@ to %@", table: "MCP", label(input.start), label(input.end))
        }
    }
}
