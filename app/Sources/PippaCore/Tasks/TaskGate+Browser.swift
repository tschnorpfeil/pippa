import Foundation

/// A step on a page as the person saw it on its card, without anything that dies with the page: no ref, no snapshot. After
/// the yes it is looked for on the page as it is then, and done only when everything here is there exactly once.
struct BrowserPlan: Codable, Equatable {
    /// An element by all that says what it is and where it leads.
    struct Target: Codable, Equatable {
        var role: String, name: String, type: String?, value: String?
        var href: String?, submits: Bool, formAction: String?, sendsTo: String?
        var inForm: Bool, opensWindow: Bool, downloads: Bool

        /// `value`: only where the step depends on it. A box that is ticked by now would be unticked by the same click.
        init(_ element: BrowserElementRef, withValue: Bool) {
            role = element.role; name = element.name; type = element.type; value = withValue ? element.value : nil
            href = element.href; submits = element.submitsForm; formAction = element.formAction; sendsTo = element.facts.sendsTo
            inForm = element.facts.inForm; opensWindow = element.facts.opensWindow; downloads = element.facts.downloads
        }
    }
    struct Field: Codable, Equatable { var target: Target, text: String, choose: Bool }

    /// As for `browse`; `allow`: a website a form sends to, before the form itself is asked about.
    var action: String
    var url: String?
    /// The whole address of the page.
    var page: String?
    var target: Target?
    var fields: [Field] = []
    var submit: Target?
    /// The text to type, the option to choose or the key to press.
    var value: String?
    /// Stands for what the other fields of the page held: a yes to Send was one to what stood above the button.
    var others: String?
    /// Counts the questions of the run, so that every yes is worth one step.
    var number = 0

    init(open url: URL, allowOnly: Bool = false) { action = allowOnly ? "allow" : "open"; self.url = url.absoluteString }

    init?(_ request: PippaMCPBrowserTool.Request, on page: BrowserSnapshot) {
        func element(_ ref: String?) -> BrowserElementRef? { page.refs.first { $0.ref == ref } }
        action = request.action; self.page = page.url
        value = request.action == "fill" ? request.text : request.value
        if let ref = request.ref {
            guard let found = element(ref) else { return nil }
            target = Target(found, withValue: ["click", "press"].contains(action))
        }
        for field in request.fields {
            guard let found = element(field.ref) else { return nil }
            fields.append(Field(target: Target(found, withValue: false), text: field.text, choose: field.choose))
        }
        if let ref = request.submit {
            guard let found = element(ref) else { return nil }
            submit = Target(found, withValue: true)
        }
        let own = Set(request.fields.map(\.ref) + [request.ref].compactMap { $0 })
        // A slider outside a form moves by itself, such as the one of a film.
        let rest = page.refs.filter { !own.contains($0.ref) && $0.value != nil && ($0.type?.lowercased() != "range" || $0.facts.inForm) }
        others = TaskStep.digest(rest.map { [$0.role, $0.name, $0.value ?? ""].joined(separator: "\u{1}") }.joined(separator: "\u{2}"))
    }

    init?(_ step: TaskStep) {
        guard step.tool == PippaMCPBrowserTool.name, let plan = try? JSONDecoder().decode(Self.self, from: Data(step.arguments.utf8)) else { return nil }
        self = plan
    }
    var arguments: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
    func isSame(_ other: Self) -> Bool { var other = other; other.number = number; return self == other }

    /// Whether the yes to `step` is one to this step with these words.
    func fits(_ step: TaskStep, _ prompt: (title: String, message: String)) -> Bool {
        let digest = TaskGate.digest(prompt)
        return Self(step)?.isSame(self) == true && [digest, TaskStep.repeatCard + digest].contains(step.card)
    }

    /// The same step with the refs of this page. `nil`: something it needs is not there, or is there more than once.
    func request(on page: BrowserSnapshot) -> PippaMCPBrowserTool.Request? {
        guard page.url == self.page else { return nil }
        func ref(_ target: Target, withValue: Bool) -> String? {
            let found = page.refs.filter { Target($0, withValue: withValue) == target }
            return found.count == 1 ? found[0].ref : nil
        }
        var request = PippaMCPBrowserTool.Request(action: action)
        request.snapshotId = page.snapshotId
        if action == "fill" { request.text = value } else { request.value = value }
        if let target {
            guard let found = ref(target, withValue: ["click", "press"].contains(action)) else { return nil }
            request.ref = found
        }
        for field in fields {
            guard let found = ref(field.target, withValue: false) else { return nil }
            request.fields.append(BrowserFormField(ref: found, text: field.text, choose: field.choose))
        }
        if let submit {
            guard let found = ref(submit, withValue: true) else { return nil }
            request.submit = found
        }
        guard Self(request, on: page)?.isSame(self) == true else { return nil }
        return request
    }
}

/// The browser in a run: what asks in the chat becomes a question of the task. The yes is kept as a `BrowserPlan` and carried
/// out by Pippa herself (`PippaMCPBrowserTool.carryOut`), at most once.
extension TaskGate {
    static func digest(_ prompt: (title: String, message: String)) -> String { TaskStep.digest(prompt.title + "\n\n" + prompt.message) }

    private func steps() async -> [(step: TaskStep, plan: BrowserPlan)] {
        ((try? await store.steps(claim.run)) ?? []).compactMap { step in BrowserPlan(step).map { (step, $0) } }
    }
    private static func isNo(_ step: TaskStep) -> Bool { step.result == TaskStep.declined || step.isRepeat && step.result == TaskStep.settledByPerson }

    /// What the person allowed and refused earlier in this task, before the first page of a turn. A no holds for the address
    /// a link leads to as well, as in the chat.
    func recall(into approvals: PippaMCPBrowserApprovals, turn: UUID?) async {
        guard !recalled.withLock({ done in defer { done = true }; return done }) else { return }
        let run = try? await store.run(claim.run)
        for site in sites + (run?.sites ?? []) { approvals.approve(site, turn: turn) }
        for (step, plan) in await steps() where Self.isNo(step) {
            guard let url = (plan.url ?? (plan.action == "click" ? plan.target?.href : nil)).flatMap(URL.init),
                  plan.page.flatMap(URL.init).map({ BrowserClickRules.sameDocument(url, $0) }) != true else { continue }
            approvals.refuse(url, turn: turn)
        }
    }

    /// Puts a step to the person, with the words of the chat's card. Nothing happened yet.
    func putToPerson(_ plan: BrowserPlan, _ prompt: (title: String, message: String), note: String, at page: String?) async -> PippaMCPToolResult {
        let before = await steps(), same = before.filter { $0.plan.isSame(plan) }
        if same.contains(where: { Self.isNo($0.step) }) {
            return PippaMCPTools.notDispatched("declined", isError: false, next: "The person said no to this earlier in this task. Nothing happened. Do not try another way.")
        }
        var plan = plan, title = prompt.title, message = prompt.message, options: [String] = [], card = Self.digest(prompt)
        plan.number = (before.map(\.plan.number).max() ?? 0) + 1
        if before.contains(where: { $0.step.state == .unclear }) {
            title = L("Do this again?", table: "MCP")
            message = L("Pippa was interrupted and can’t tell whether this already happened. Please look first.", table: "MCP") + "\n\n" + message
            options = [L("Don’t Repeat", table: "MCP"), L("Do It Again", table: "MCP")]
            card = TaskStep.repeatCard + card
        } else if same.contains(where: { $0.step.state == .finished }) {
            message += "\n\n" + L("You already said yes to this in this task. It may have happened.", table: "MCP")
        }
        let arguments = plan.arguments, key = TaskStep.key(PippaMCPBrowserTool.name, arguments)
        let question = TaskQuestion(kind: .call(key: key), title: title, message: message, options: options, page: page)
        do { try await store.holdStep(claim, tool: PippaMCPBrowserTool.name, arguments: arguments, card: card, question: question, note: note) }
        catch { return PippaMCPTools.notDispatched("cancelled", tell: PippaMCPWriteTools.stoppedText) }
        onHold(false)
        return Self.waiting
    }

    /// The page is the person's now: the run goes on when they say so.
    func handOver(_ turn: TaskQuestion.Kind.Turn, at page: String?) async -> PippaMCPToolResult {
        let site = PippaMCPBrowserTool.shortHost(page.flatMap(URL.init)?.host(percentEncoded: false) ?? "")
        let question = turn == .signIn
            ? TaskQuestion(kind: .page(turn), title: L("Please sign in or finish the check yourself", table: "MCP"),
                           message: L("Show the page on %@, do it there, then click Done. Pippa goes on after that. She never asks for your password.", table: "MCP", site),
                           options: [L("Done", table: "MCP")], takesText: true, page: page)
            : TaskQuestion(kind: .page(turn), title: L("You have the page", table: "MCP"), message: L("Click Done when Pippa may go on with it.", table: "MCP"),
                           options: [L("Done", table: "MCP")], takesText: true, page: page)
        do { try await store.ask(claim, question) } catch { return PippaMCPTools.notDispatched("cancelled", tell: PippaMCPWriteTools.stoppedText) }
        onHold(false)
        return PippaMCPTools.notDispatched("waiting_for_person", isError: false,
            next: "The page needs the person. Pippa asks them and goes on here afterwards. End your turn now without more tools.")
    }

    /// Two other tasks have a page open. No clock: each try would cost a turn of the AI, and they may wait for the person for days.
    func waitForBrowser() async -> PippaMCPToolResult {
        do { try await store.wait(claim, .browser, until: nil) } catch { return PippaMCPTools.notDispatched("cancelled", tell: PippaMCPWriteTools.stoppedText) }
        onHold(false)
        return PippaMCPTools.notDispatched("waiting_for_browser", isError: false,
            next: "Other tasks have their pages open. Pippa goes on here when there is room: then make this call again. End your turn now without more tools.")
    }

    /// Whether the person already said they are done with the sign-in on this website.
    func isSignedIn(at page: String) async -> Bool {
        guard let site = URL(string: page).flatMap(PippaMCPBrowserTool.normalizedHost) else { return false }
        return (try? await store.run(claim.run))?.signedIn?.contains(site) == true
    }
    var lastPage: URL? { get async { (try? await store.run(claim.run))?.page.flatMap(URL.init) } }
    func allow(_ site: String) async -> Bool { (try? await store.allow(site, claim)) != nil }

    /// On disk before the step touches the page. `false`: the run is over, or the step was begun before.
    func begins(_ step: TaskStep) async -> Bool {
        if case .go? = try? await store.beginStep(claim, tool: step.tool, arguments: step.arguments) { return true }
        return false
    }
    /// What came of it, without a word of the page: these notes stand in Pi's next message.
    func ended(_ step: TaskStep, _ outcome: PippaMCPToolResult, isStopped: Bool = false) async {
        let value = (try? JSONSerialization.jsonObject(with: Data(outcome.text.utf8))) as? [String: Any] ?? [:]
        let status = value["status"] as? String ?? "", reached = value["dispatched"] as? Bool == true
        // The page took the step, and what it led to was a sign-in, a file or an address that stays closed.
        if value["done"] as? Bool == true || reached && !isStopped && ["handoff_required", "blocked", "cancelled"].contains(status) {
            try? await store.endStep(claim.run, key: step.key, result: #"{"done":true,"next":"Call browse with action snapshot to see the page now."}"#)
        } else if value["done"] as? Bool == false, !reached {
            try? await store.endStep(claim.run, key: step.key, result: nil)
        } else {
            try? await store.endStep(claim.run, key: step.key, result: #"{"done":false,"status":"unclear"}"#, unclear: true)
        }
    }
    /// The yes keeps its worth while the run waits for room in the browser.
    var waitsForRoom: Bool { get async { (try? await store.run(claim.run))?.wait == .browser } }
    func lapse(_ step: TaskStep) async { try? await store.lapse(claim.run, key: step.key) }
}
