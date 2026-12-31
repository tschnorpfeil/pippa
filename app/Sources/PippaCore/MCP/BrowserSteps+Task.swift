import Foundation

/// `browse` in a task: how a step waits for its yes, and how it is done after it.
extension PippaMCPBrowserTool {
    static let onlyReads = PippaMCPTools.notDispatched("not_in_task", error: "This task may only read. It can open pages and follow plain links, nothing else.")

    /// Puts a step to the person. `yes`: one that was given for something else than what is there now; it is worth nothing any more.
    func ask(_ task: TaskGate, _ plan: BrowserPlan, _ prompt: (title: String, message: String), at page: String?, about elements: [BrowserElementRef] = [],
             insteadOf yes: TaskStep? = nil) async -> PippaMCPToolResult {
        if let yes { await task.lapse(yes) }
        guard !writes.snapshot.cancelled else { return stopped }
        return await task.putToPerson(plan, prompt, note: String(record(prompt.message, about: elements).split(whereSeparator: \.isNewline).joined(separator: " ").prefix(400)), at: page)
    }

    /// After a step or a look: a sign-in is the person's, and an address the page wanted without a yes is a question.
    func followUp(_ task: TaskGate, _ outcome: Outcome, _ browser: any BrowserOperating) async -> PippaMCPToolResult {
        let wanted = host.browserApprovals.takeWanted()
        guard !writes.snapshot.cancelled else { return outcome.result }
        switch outcome.need {
        case .room?: return await task.waitForBrowser()
        case .signIn(let page)?:
            host.onBrowserHandoff?("login", page)
            return await task.handOver(.signIn, at: page)
        case nil: break
        }
        guard let wanted, Self.isAllowedURL(wanted), let name = Self.normalizedHost(wanted) else { return outcome.result }
        guard task.mayChange || !BrowserClickRules.acts(wanted) else { return Self.onlyReads }
        let isNew = !host.browserApprovals.approved(name, turn: turn)
        var page = outcome.page?.url
        if page == nil { page = await browser.currentSnapshot(conversation: conversation)?.url }
        return await ask(task, BrowserPlan(open: wanted), Self.openHostPrompt(wanted, lasts: isNew, inTask: true), at: page)
    }

    /// An address that may be loaded again without a question: allowed in this task, and one that only shows something.
    func reopens(_ url: URL?) async -> URL? {
        guard let url, Self.isAllowedURL(url), !BrowserClickRules.acts(url), let name = Self.normalizedHost(url),
              host.browserApprovals.approved(name, turn: turn), !host.browserApprovals.refuses(url, turn: turn), !(await host.resolveHostIsPrivate(name)) else { return nil }
        return url
    }

    /// Does the step the person said yes to, at most once: the page is read anew, and what the card named must be there exactly
    /// once, with the same values around it. Otherwise nothing happens and the yes is over.
    func carryOut(_ step: TaskStep) async -> PippaMCPToolResult {
        guard let task = host.task, let browser = host.browser, let plan = BrowserPlan(step) else { await host.task?.lapse(step); return unavailable() }
        await task.recall(into: host.browserApprovals, turn: turn)
        var request: Request?
        if let raw = plan.url {
            guard let url = URL(string: raw), let name = Self.normalizedHost(url) else { await task.lapse(step); return unavailable() }
            if plan.action == "allow" {
                if await task.allow(name), await task.begins(step) {
                    host.browserApprovals.approve(name, turn: turn)
                    try? await task.store.endStep(task.claim.run, key: step.key, result: #"{"done":true,"next":"Only the website is allowed now, nothing was sent. Take a snapshot and do the step again: the person is asked about it."}"#)
                }
                return Self.done([:], source: nil, next: "")
            }
            request = Request(action: "open", url: url)
        } else {
            // A yes on a card about the page is one to go on with it.
            _ = await browser.hand(conversation: conversation, answered: true)
            var look = await perform(.snapshot, request: Request(action: "snapshot"), browser: browser, detail: "", mutating: false)
            if look.isNothingOpen, let url = await reopens(plan.page.flatMap(URL.init)) {
                look = await perform(.open(url), request: Request(action: "snapshot"), browser: browser, detail: "", mutating: false)
            }
            if look.need == .room { return await task.waitForBrowser() }
            // Where the page wanted to go meanwhile is nothing this yes was about.
            _ = host.browserApprovals.takeWanted()
            request = look.page.flatMap(plan.request)
        }
        var result = Self.stale("The page is not what the person said yes to.")
        if let request { result = await run(request, yes: step).0 }
        // Still only allowed: it was not done. When Pippa quits meanwhile, the yes waits for her.
        if !writes.snapshot.cancelled, await !task.waitsForRoom { await task.lapse(step) }
        return result
    }
}
