import Foundation
import PippaCore
import PiRPC
import SQLite3

/// `whatsapp_search` against an invented database with WhatsApp's tables. No real chats.
func runWhatsAppChecks() async {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("pippa-whatsapp-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: home) }
    var berlin = Calendar(identifier: .gregorian)
    berlin.timeZone = TimeZone(identifier: "Europe/Berlin")!
    let recipe = "150 Gramm Sanella, 150 Gramm Zucker, dann 4 Eier und rühren. Dann 250 Gramm Mehl und Sahne. Gutes Gelingen"

    /// A folder as WhatsApp keeps it. `open`: WhatsApp runs, the newest message is only in the write-ahead log.
    func folder(_ name: String, drop: String? = nil, open: Bool = false) -> (url: URL, db: OpaquePointer?) {
        let folder = home.appendingPathComponent(name).appendingPathComponent(WhatsAppChats.folderName)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var db: OpaquePointer?
        sqlite3_open(folder.appendingPathComponent("ChatStorage.sqlite").path, &db)
        func run(_ sql: String) { if sqlite3_exec(db, sql, nil, nil, nil) != SQLITE_OK { print("  fixture: \(String(cString: sqlite3_errmsg(db)))") } }
        func day(_ y: Int, _ m: Int, _ d: Int) -> Double { berlin.date(from: DateComponents(year: y, month: m, day: d, hour: 18))!.timeIntervalSinceReferenceDate }
        run("""
        PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0;
        CREATE TABLE ZWAMESSAGE (Z_PK INTEGER PRIMARY KEY, ZISFROMME INTEGER, ZMESSAGETYPE INTEGER, ZCHATSESSION INTEGER, ZGROUPMEMBER INTEGER, ZMEDIAITEM INTEGER, ZMESSAGEDATE TIMESTAMP, \(drop ?? "ZTEXT") VARCHAR);
        CREATE TABLE ZWACHATSESSION (Z_PK INTEGER PRIMARY KEY, ZSESSIONTYPE INTEGER, ZHIDDEN INTEGER, ZREMOVED INTEGER, ZPARTNERNAME VARCHAR);
        CREATE TABLE ZWAGROUPMEMBER (Z_PK INTEGER PRIMARY KEY, ZCHATSESSION INTEGER, ZCONTACTNAME VARCHAR, ZFIRSTNAME VARCHAR, ZMEMBERJID VARCHAR);
        CREATE TABLE ZWAMEDIAITEM (Z_PK INTEGER PRIMARY KEY, ZTITLE VARCHAR);
        CREATE TABLE ZWAPROFILEPUSHNAME (ZJID VARCHAR, ZPUSHNAME VARCHAR);
        INSERT INTO ZWACHATSESSION VALUES (1, 0, 0, 0, '\u{200E}Mama ❤️'), (2, 1, 0, 0, 'Verein'), (3, 0, 1, 0, 'Versteckt'), (4, 3, 0, 0, 'Status'), (5, 0, 0, 0, 'Mamadou');
        INSERT INTO ZWAGROUPMEMBER VALUES (1, 2, NULL, 'Jo', 'jo@x'), (2, 3, 'Karla', NULL, 'karla@x'); INSERT INTO ZWAPROFILEPUSHNAME VALUES ('jo@x', 'Jo Beispiel'); INSERT INTO ZWAMEDIAITEM VALUES (1, 'Einkaufszettel: Mehl');
        """)
        guard drop == nil else { sqlite3_close(db); return (folder, nil) }
        run("""
        INSERT INTO ZWAMESSAGE VALUES (1, 0, 0, 1, NULL, NULL, \(day(2025, 12, 20)), 'Heiligabend gibt es Waffeln'), (2, 1, 1, 1, NULL, NULL, \(day(2025, 12, 25)), NULL),
          (3, 0, 0, 1, NULL, NULL, \(day(2025, 12, 26)), '\(recipe)'), (4, 0, 1, 2, 1, 1, \(day(2026, 3, 1)), NULL), (5, 0, 0, 3, NULL, NULL, \(day(2026, 3, 2)), 'Mehl geheim'),
          (6, 0, 0, 4, NULL, NULL, \(day(2026, 3, 3)), 'Mehl im Status'), (7, 0, 0, 5, NULL, NULL, \(day(2026, 3, 4)), 'Mehl aus Mali'), (8, 0, 10, 2, 1, NULL, \(day(2026, 3, 5)), 'Mehl trat bei');
        """)
        if !open { sqlite3_exec(db, "PRAGMA wal_checkpoint(TRUNCATE)", nil, nil, nil); sqlite3_close(db); return (folder, nil) }
        run("PRAGMA wal_checkpoint(TRUNCATE); INSERT INTO ZWAMESSAGE VALUES (9, 1, 0, 1, NULL, NULL, \(day(2026, 4, 1)), 'Danke für das Mehl')")
        return (folder, db)
    }
    func tools(_ url: URL, _ change: (inout PippaMCPHost) -> Void = { _ in }) -> PippaMCPTools {
        var host = PippaMCPHost.demo()
        host.calendar = berlin; host.turns = PippaMCPTurns(); host.whatsApp = WhatsAppChats(folder: url)
        change(&host)
        return PippaMCPTools(host: host)
    }
    func send(_ tools: PippaMCPTools, _ method: String, _ params: [String: Any]) async -> [String: Any] {
        let body = (try? JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": method, "params": params])) ?? Data()
        return (await tools.handle(body).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
    }
    func ask(_ tools: PippaMCPTools, _ arguments: [String: Any]) async -> (json: [String: Any], messages: [[String: Any]], ids: [String]) {
        let reply = await send(tools, "tools/call", ["name": "whatsapp_search", "arguments": arguments])
        let text = (((reply["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String) ?? "{}"
        let json = (try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]) ?? [:]
        let messages = (json["data"] as? [String: Any])?["messages"] as? [[String: Any]] ?? []
        return (json, messages, messages.compactMap { $0["id"] as? String })
    }
    func listed(_ tools: PippaMCPTools) async -> Bool {
        let reply = await send(tools, "tools/list", [:])
        return ((reply["result"] as? [String: Any])?["tools"] as? [[String: Any]] ?? []).contains { $0["name"] as? String == "whatsapp_search" }
    }

    let closed = folder("closed").url
    await checkAsync("WhatsApp: a recipe from “my mum” is found by its ingredients, most matching words first; hidden chats, status posts and notices stay out") {
        let t = tools(closed)
        let named = await ask(t, ["query": "Waffelrezept", "person": "meiner Mum"]), found = await ask(t, ["query": "Mehl, Eier Zucker Butter", "person": "Mum"])
        let all = await ask(t, ["query": "mehl eier"]), unknown = await ask(t, ["query": "Mehl", "person": "Berta"]), hidden = await ask(t, ["person": "Karla"])
        return named.ids.isEmpty && named.json["read"] as? Bool == true && (named.json["next"] as? String)?.contains("ingredients") == true
            && found.ids == ["w3"] && found.messages[0]["text"] as? String == recipe && found.messages[0]["matched"] as? Int == 3
            && all.ids == ["w3", "w7", "w4"] && all.messages[2]["from"] as? String == "Jo Beispiel" && all.messages[2]["kind"] as? String == "photo"
            && (unknown.json["data"] as? [String: Any])?["person_known"] as? Bool == false
            && (hidden.json["data"] as? [String: Any])?["person_known"] as? Bool == false
    }
    await checkAsync("WhatsApp: what was said around a message, days in the person's time zone, and refused arguments") {
        let t = tools(closed)
        let around = await ask(t, ["id": "w3"]), newest = await ask(t, ["person": "Mama"]), day = await ask(t, ["start": "2025-12-26", "end": "2025-12-26"])
        var refused = true
        for bad in [["id": "w99"], ["id": "w5"], ["id": "3"], [:], ["query": "x"], ["start": "2025-13-01"], ["query": "Mehl", "limit": 5], ["id": "w3", "query": "Mehl"]] as [[String: Any]] {
            let r = await ask(t, bad)
            if r.json["read"] as? Bool != false { print("  accepted: \(bad)"); refused = false }
        }
        return around.ids == ["w1", "w2", "w3"] && around.messages[1]["from"] as? String == "me" && newest.ids == ["w3", "w2", "w1"] && day.ids == ["w3"] && refused
    }
    await checkAsync("WhatsApp: read-only in its folder, closed or running, with the newest message from the running app") {
        func state(_ url: URL) -> [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).sorted().map { name in
                let info = try? FileManager.default.attributesOfItem(atPath: url.appendingPathComponent(name).path)
                return "\(name) \(info?[.size] ?? "") \(info?[.modificationDate] ?? "")"
            }
        }
        let running = folder("running", open: true)
        defer { sqlite3_close(running.db) }
        let before = [state(closed), state(running.url)]
        let a = await ask(tools(closed), ["query": "Mehl", "person": "Mama"]), b = await ask(tools(running.url), ["query": "Mehl", "person": "Mama"])
        return a.ids == ["w3"] && b.ids == ["w9", "w3"] && before == [state(closed), state(running.url)]
    }
    await checkAsync("WhatsApp: a changed database, a missing folder and the switch say what is wrong, never “no such message”") {
        let changed = await ask(tools(folder("changed", drop: "ZBODY").url), ["query": "Mehl"])
        let gone = await ask(tools(home.appendingPathComponent("nowhere")), ["query": "Mehl"])
        let off = await ask(tools(closed) { $0.whatsAppAllowed = { false } }, ["query": "Mehl"])
        return [changed, gone, off].map { $0.json["status"] as? String } == ["changed", "needs_access", "off"]
            && [changed, gone, off].allSatisfy { $0.json["read"] as? Bool == false && ($0.json["tell"] as? String)?.contains("WhatsApp") == true }
    }
    await checkAsync("WhatsApp: only for the AI on this Mac: not listed or callable for an online AI or a routine, never offered for sharing, closed to the shell and file tools") {
        let on = await listed(tools(closed)), off = await listed(tools(closed) { $0.whatsApp = nil })
        let online = tools(closed) { $0.egress = PippaMCPEgress(rules: SourceSharing(), web: true) }, routine = tools(closed) { $0.readOnly = true }
        let onlineLists = await listed(online), routineLists = await listed(routine)
        let onlineCall = await ask(online, ["query": "Mehl"]), routineCall = await ask(routine, ["query": "Mehl"])
        let file = WhatsAppChats.usualFolder(home: home).appendingPathComponent("ChatStorage.sqlite")
        let paths = ProtectedPaths.app(support: home.appendingPathComponent("support"), home: home, environment: [:])
        var rules = SourceSharing(); rules[.chats] = .ask
        var restricted = PippaPiLaunch.Capabilities(online: .init()); restricted.whatsApp = true
        var background = PippaPiLaunch.Capabilities(readOnly: true); background.whatsApp = true
        return on && !off && !onlineLists && !routineLists && onlineCall.messages.isEmpty && routineCall.messages.isEmpty
            && !restricted.whatsApp && !background.whatsApp
            && SharingSource.read(byTool: "mcp__pippa__whatsapp_search") == [.chats] && !rules.mayOffer([.chats]) && !rules.mayOffer([.mail, .chats]) && rules.mayOffer([.mail])
            && paths.contains(file) && paths.environment["PIPPA_PROTECTED_PATHS"]?.contains("WhatsApp") == true
    }
}
