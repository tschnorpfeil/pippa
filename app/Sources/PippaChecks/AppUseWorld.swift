import CoreGraphics
import Foundation
import PippaCore

// What the checks of `app_use` share: the invented app, a person who answers the cards, and the tool as Pi calls it.

/// The frame, the line and Stop, invented: answers what the person does and keeps what they were shown.
final class AppUseTestStage: AppUseStaging, @unchecked Sendable {
    let moments = LockedBox<[AppUseMoment]>([])
    let admission = LockedBox<AppUseAdmission>(.go)
    let answered = LockedBox<[Bool]>([])
    /// What the gate says right before an action.
    let gate = LockedBox<AppUseAdmission>(.go)
    /// How many more actions the person lets pass before they take over. `nil`: all.
    let actions = LockedBox<Int?>(nil)
    func show(_ moment: AppUseMoment) async { moments.mutate { $0.append(moment) } }
    func admit(_ app: AppUseApp, answered yes: Bool) async -> AppUseAdmission { answered.mutate { $0.append(yes) }; return admission.value }
    func standing(_ app: AppUseApp) -> AppUseAdmission {
        guard let left = actions.value else { return gate.value }
        actions.mutate { $0 = max(0, left - 1) }
        return left > 0 ? gate.value : .paused
    }
}

/// The Vault as its stream builds it, with one invented value: it asks itself, and its redaction knows the value before it
/// is typed. A window with the word "verstreut" in it can't be cleaned.
struct AppUseTestVault: AppUseTextResolving {
    var value: String?
    let asked = LockedBox<[AppUseDestination]>([])
    let known = LockedBox<String?>(nil)
    func inspect(_ text: String) -> AppUseTextKind { text.contains("{{vault:") ? .secret : .plain }
    func resolve(_ text: String, for destination: AppUseDestination, turn: UUID?, isLive: @escaping @Sendable () -> Bool) async -> Result<String, AppUseRefusal> {
        asked.mutate { $0.append(destination) }
        guard let value, isLive() else { return .failure(AppUseRefusal(status: "cancelled", tell: "Gesperrt.")) }
        known.mutate { $0 = value }
        return .success(value)
    }
    func clean(_ texts: [String], from app: AppUseApp) async -> [String]? {
        guard let value = known.value else { return texts }
        return texts.contains("verstreut") ? nil : texts.map { $0.replacingOccurrences(of: value, with: "[IBAN]", options: .caseInsensitive) }
    }
}

/// Takes no text and stops answering when something is pressed.
final class AppUseDeafApp: AppOperating, @unchecked Sendable {
    let app = DemoAppOperator()
    func access() -> IntegrationAccess { .granted }
    func requestAccess() -> IntegrationAccess { .granted }
    func runningApps() async -> [AppUseApp] { await app.runningApps() }
    func look(at target: AppUseApp) async throws -> AppWindowView { try await app.look(at: target) }
    func recheck(_ element: AppElement, in view: AppWindowView) async throws -> AppElement { try await app.recheck(element, in: view) }
    func menuItem(_ path: [String], exact: Bool, in target: AppUseApp) async throws -> AppMenuItem { try await app.menuItem(path, exact: exact, in: target) }
    func perform(_ step: AppStep, on element: AppElement, menu: AppMenuItem?, in view: AppWindowView, go: @escaping @Sendable () -> Bool) async throws -> Bool? {
        if case .set = step { return false }
        throw AppUseError.failed(dispatched: true)
    }
}

/// What the AI gets back.
struct AppUseReply {
    var json: [String: Any]
    var isError: Bool
    var text: String

    var status: String { json["status"] as? String ?? "" }
    var tell: String { json["tell"] as? String ?? "" }
    var data: [String: Any] { json["data"] as? [String: Any] ?? [:] }
    var elements: [String] { data["elements"] as? [String] ?? [] }
    var changed: [String] { data["changed"] as? [String] ?? [] }
    var menuRef: String { String((data["menus"] as? String ?? "").prefix { $0 != " " }) }
    /// The ref in front of the first line that contains `text`.
    func ref(_ text: String) -> String {
        (elements + changed).first { $0.hasPrefix("@") && $0.contains(text) }.map { String($0.prefix { $0 != " " }) } ?? "@a999999"
    }
}

extension AppUseCard {
    /// Everything the person reads on it.
    var words: String { title + "\n" + message }
}

struct AppUseWorld {
    var tools: PippaMCPTools
    let app: DemoAppOperator
    let stage: AppUseTestStage
    let cards: LockedBox<[AppUseCard]>
    let notes: LockedBox<[PippaMCPReadNote]>
    let turns: PippaMCPTurns
    let turn: PippaMCPTurn
    let allowed: LockedBox<Bool>

    /// `answer`: what the person presses on each card. `forThisAnswer` where a card does not offer it counts for that step.
    init(_ app: DemoAppOperator = DemoAppOperator(), answer: (@Sendable (AppUseCard) -> AppUseAnswer)? = { _ in .forThisAnswer }, journal: Executor? = nil,
         text: (any AppUseTextResolving)? = nil, staged: Bool = true, session: AppUseSession = AppUseSession(), change: (inout PippaMCPHost) -> Void = { _ in }) {
        let demo = DemoIntegrations(granted: true)
        var host = PippaMCPHost(integrations: demo, sheets: DemoSheetReader(granted: true), hostData: DemoHostData(integrations: demo, now: Date()))
        let turns = PippaMCPTurns(), turn = PippaMCPTurn()
        turns.begin(turn)
        host.turns = turns; host.requireActiveWriteTurn = true
        let stage = AppUseTestStage(), cards = LockedBox<[AppUseCard]>([]), notes = LockedBox<[PippaMCPReadNote]>([]), allowed = LockedBox(true)
        host.appUse = app; host.appUseSession = session; host.appUseWaits = [.zero]
        host.appUseAllowed = { allowed.value }
        if staged { host.appUseStage = stage }
        if let text { host.appUseText = text }
        if let answer { host.confirmAppUse = { card in cards.mutate { $0.append(card) }; return answer(card) } }
        host.reminderJournal = journal
        host.onRead = { note in notes.mutate { $0.append(note) } }
        change(&host)
        self.tools = PippaMCPTools(host: host); self.app = app; self.stage = stage; self.cards = cards; self.notes = notes
        self.turns = turns; self.turn = turn; self.allowed = allowed
    }

    func rpc(_ method: String, _ params: [String: Any]) async -> [String: Any] {
        let body = try! JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": method, "params": params])
        return await tools.handle(body).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    }
    func use(_ arguments: [String: Any]) async -> AppUseReply {
        let result = await rpc("tools/call", ["name": "app_use", "arguments": arguments])["result"] as? [String: Any] ?? [:]
        let text = ((result["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        return AppUseReply(json: (try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]) ?? [:], isError: result["isError"] as? Bool ?? true, text: text)
    }
    func names() async -> [String] {
        ((await rpc("tools/list", [:])["result"] as? [String: Any])?["tools"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
    }
    @discardableResult func see() async -> AppUseReply { await use(["action": "see", "app": "Numbers"]) }
    @discardableResult func act(_ kind: String, _ ref: String, _ text: String? = nil) async -> AppUseReply {
        var arguments = ["action": "act", "do": kind, "ref": ref]
        arguments["text"] = text
        return await use(arguments)
    }
    /// The cards after the first look's.
    var stepCards: [AppUseCard] { Array(cards.value.dropFirst()) }

    /// Invented elements.
    @Sendable static func button(_ id: Int, _ name: String, enabled: Bool = true) -> DemoAppOperator.Node {
        DemoAppOperator.Node(id, AppNode(role: "AXButton", name: name, enabled: enabled, actions: ["AXPress"]))
    }
    @Sendable static func text(_ id: Int, _ value: String) -> DemoAppOperator.Node { DemoAppOperator.Node(id, AppNode(role: "AXStaticText", value: value)) }
    @Sendable static func window(_ children: [DemoAppOperator.Node], name: String = "Dokumente") -> DemoAppOperator.Node {
        DemoAppOperator.Node(1, AppNode(role: "AXWindow", subrole: "AXStandardWindow", name: name), children)
    }
    /// A table with a text and a Delete button in each row, ids 310, 320 …: row, 311: text, 319: button.
    @Sendable static func rows(_ names: [String]) -> DemoAppOperator.Node {
        window([DemoAppOperator.Node(300, AppNode(role: "AXTable", name: "Liste"), names.enumerated().map { index, name in
            let id = 310 + index * 10
            return DemoAppOperator.Node(id, AppNode(role: "AXRow", settable: ["AXSelected"], index: index), [text(id + 1, name), button(id + 9, "Löschen")])
        })])
    }
}
