import Foundation
import PippaCore
import WebKit

/// Tasks in the real browser, beside a chat that uses it at the same time: on the lab's pages, with the real store and gate.
extension BrowserChecks {
    /// One turn of a task, wired as `TaskEngine` does it.
    @MainActor
    private struct Working {
        let store: TaskStore, run: UUID, key: String, turns: PippaMCPTurns, turn: PippaMCPTurn, tools: PippaMCPTools

        init(_ pool: WKBrowserSession, _ folder: URL, _ name: String) async throws {
            store = try TaskStore(baseDirectory: folder.appendingPathComponent("task-" + name), process: UUID())
            if try await store.overviews().isEmpty { _ = try await store.add(PippaTask(title: name, goal: "Erfunden.", mayChange: true, ai: .thisMac, sites: ["shop.example.org"]), request: name) }
            try await store.recover()
            guard let next = try await store.claimNext(now: .distantFuture) else { throw PippaError.notAvailable }
            run = next.run.id; key = next.run.id.uuidString.lowercased(); turns = PippaMCPTurns()
            turn = PippaMCPTurn(id: run, conversation: key)
            var host = PippaMCPHost.demo()
            host.turns = turns; host.requireActiveWriteTurn = true
            host.resolveHostIsPrivate = { $0 == "intranet.example.org" }
            host.browserApprovals = PippaMCPBrowserApprovals()
            host.browser = pool.openTask(key, turns: turns, approvals: host.browserApprovals)
            host.task = TaskGate(store: store, claim: next.claim, mayChange: true, browses: true, sites: next.task.sites ?? [], onHold: { _ in })
            let key = key
            host.onBrowserHandoff = { _, _ in Task { @MainActor in pool.showHandoff("Bitte melde dich an.", conversation: key) } }
            tools = PippaMCPTools(host: host)
            turns.begin(turn)
        }
        func browse(_ arguments: [String: Any]) async -> BrowserLabWorld.Result {
            let text = await tools.run("browse", json: String(decoding: (try? JSONSerialization.data(withJSONObject: arguments)) ?? Data(), as: UTF8.self))
            return .init(json: (try? JSONSerialization.jsonObject(with: Data(text.text.utf8))) as? [String: Any] ?? [:], text: text.text, isError: text.isError)
        }
        var question: TaskQuestion? { get async { try? await store.run(run).question } }
        func carryOut() async { if let step = try? await store.allowedStep(run) { await tools.carryOut(step) } }
        /// The turn ends as in the engine, and the person answers.
        func rest(_ pool: WKBrowserSession, answer: TaskAnswer.Reply? = nil) async throws {
            turns.end(turn); pool.restTask(key)
            if let answer, let question = await question { try await store.answer(run, question: question.id, answer) }
        }
    }

    static func tasks(_ lab: BrowserLab, _ folder: URL) async -> [(Bool, String)] {
        var out: [(Bool, String)] = []
        func add(_ isRight: Bool, _ name: String, _ detail: @autoclosure () -> String = "") { if !isRight { print("  \(name): \(detail().prefix(700))") }; out.append((isRight, "task: " + name)) }
        do {
            let w = BrowserLabWorld(lab, files: folder.appendingPathComponent("chat")), pool = w.pool

            // Redirects and windows to a website nobody allowed.
            var one = try await Working(pool, folder, "away")
            let led = await one.browse(["action": "open", "url": "http://shop.example.org/away-by-redirect"]), asked = await one.question
            add(led.status == "waiting_for_person" && asked?.message.contains("http://other.example.net/") == true && !lab.requests.contains { $0.host == "other.example.net" },
                "a redirect to another website becomes a question, and nothing of it is loaded", led.text)
            try await one.rest(pool, answer: .no)
            one = try await Working(pool, folder, "away")
            _ = await one.browse(["action": "open", "url": "http://shop.example.org/popout"])
            _ = await one.browse(["action": "click", "ref": "@e1"])
            try await one.rest(pool, answer: .yes)
            one = try await Working(pool, folder, "away")
            await one.carryOut()
            let popup = await one.question
            add(popup?.message.contains("http://other.example.net/fenster") == true && !lab.requests.contains { $0.host == "other.example.net" } && pool.tab(for: one.key).popupWebView == nil,
                "a window to another website becomes a question, and nothing of it is loaded", "\(String(describing: popup)) \(lab.requests.suffix(4))")
            pool.stopTask(one.key)

            // A whole form, sent once, by a Pippa that was started again in between.
            lab.clear()
            var form = try await Working(pool, folder, "form")
            let page = await form.browse(["action": "open", "url": "http://shop.example.org/form"])
            let wants = await form.browse(["action": "form", "fields": [["ref": page.ref("Name"), "text": "Kim"], ["ref": page.ref("Ort"), "text": "Ulm"]], "submit": page.ref("Senden")])
            let typed = try? await pool.tab(for: form.key).webView?.evaluateJavaScript("document.querySelector('[name=name]').value") as? String
            let quiet = wants.status == "waiting_for_person" && typed == "" && lab.got("POST shop.example.org/buy") == 0
            try await form.rest(pool, answer: .yes)
            pool.stopTask(form.key)
            form = try await Working(pool, folder, "form")
            await form.carryOut(); await form.carryOut()
            let sent = lab.requests.filter { $0.line == "POST shop.example.org/buy" }.map(\.body)
            add(quiet && sent == ["name=Kim&town=Ulm"], "a form is untouched before the yes, and sent exactly once after it, also after a restart", "\(wants.text) \(typed ?? "nil") \(sent)")
            // What stands above the button is part of the yes.
            _ = await form.browse(["action": "open", "url": "http://shop.example.org/form"])
            let again = await form.browse(["action": "snapshot"])
            _ = await form.browse(["action": "click", "ref": again.ref("Senden")])
            try await form.rest(pool, answer: .yes)
            _ = try? await pool.tab(for: form.key).webView?.evaluateJavaScript("document.querySelector('[name=name]').value = 'Alle'")
            form = try await Working(pool, folder, "form")
            await form.carryOut()
            let left = try await form.store.allowedStep(form.run)
            add(lab.got("POST shop.example.org/buy") == 1 && left == nil, "a form whose text changed after the yes is not sent", "\(lab.requests.suffix(3))")
            pool.stopTask(form.key)

            // The chat and a task at the same time.
            await w.open("http://shop.example.org/list")
            pool.isOpen = false
            let beside = try await Working(pool, folder, "beside")
            let inTask = await beside.browse(["action": "open", "url": "http://shop.example.org/form"])
            w.nextAnswer()
            let mine = pool.tab(for: beside.key)
            add(inTask.done && mine.isWorking && mine.latestSnapshot != nil && !pool.isOpen && pool.displayedKey == "lab" && w.asked == ["open"],
                "a task opens its page without the panel, and a new answer in the chat ends nothing of it", "\(inTask.text) \(pool.isOpen) \(pool.displayedKey) \(w.asked)")
            await w.open("http://shop.example.org/list")
            add(w.asked == ["open", "open"], "what the task may open is no yes for the chat", "\(w.asked)")
            pool.takeOver()
            let goesOn = await beside.browse(["action": "snapshot"]), waits = pool.isPaused
            pool.giveBack()
            add(goesOn.done && waits, "Take Over in the chat's page does not hold the task", goesOn.text)

            // The pool is full of other pages; the task's stays, and a third task waits.
            try await beside.rest(pool)
            for name in ["a", "b", "c", "d"] { w.nextAnswer(in: name); _ = await w.browse(["action": "open", "url": "http://shop.example.org/list"]) }
            let two = try await Working(pool, folder, "two"), three = try await Working(pool, folder, "three")
            let second = await two.browse(["action": "open", "url": "http://shop.example.org/list"]), third = await three.browse(["action": "open", "url": "http://shop.example.org/list"])
            let state = try await three.store.run(three.run)
            let early = try await three.store.claimNext(now: Date().addingTimeInterval(7 * 86_400))
            add(mine.webView != nil && second.done && third.status == "waiting_for_browser" && state.wait == .browser && early == nil, "a waiting task keeps its page, and a third task waits for room without a turn of the AI", "\(second.text) \(third.text)")
            pool.leaveTask(beside.key)
            let freed = try await Working(pool, folder, "three"), room = await freed.browse(["action": "open", "url": "http://shop.example.org/list"])
            add(pool.tabs[beside.key] == nil && room.done, "a task that is over gives its page back, and the next one has room", room.text)
            pool.stopTask(freed.key)

            // Stop, while a page is on its way and while one goes on asking by itself.
            _ = await two.browse(["action": "open", "url": "http://shop.example.org/ticks"])
            lab.clear()
            for _ in 0..<60 where lab.got("GET shop.example.org/tick") == 0 { try? await Task.sleep(for: .milliseconds(50)) }
            let ticked = lab.got("GET shop.example.org/tick")
            let slow = Task { @MainActor in await two.browse(["action": "open", "url": "http://shop.example.org/slow"]) }
            for _ in 0..<60 where lab.got("GET shop.example.org/slow") == 0 { try? await Task.sleep(for: .milliseconds(20)) }
            two.turn.cancelWrites(); pool.stopTask(two.key)
            let ended = await slow.value
            try? await Task.sleep(for: .milliseconds(200))
            lab.clear()
            let late = await two.browse(["action": "open", "url": "http://shop.example.org/list"])
            try? await Task.sleep(for: .milliseconds(600))
            add(ticked > 0 && !ended.done && !late.done && lab.requests.isEmpty && pool.tabs[two.key] == nil, "after Stop its page neither loads nor asks for anything", "\(ticked) \(ended.text) \(late.text) \(lab.requests)")
            w.nextAnswer()
            let chat = await w.open("http://shop.example.org/list")
            add(chat.done, "Stop of a task is none of the chat", chat.text)

            // A sign-in in the task's own tab.
            var login = try await Working(pool, folder, "login")
            let needs = await login.browse(["action": "open", "url": "http://shop.example.org/login"]), sign = await login.question
            try await login.rest(pool)
            for _ in 0..<40 where pool.tab(for: login.key).handoffMessage == nil { try? await Task.sleep(for: .milliseconds(25)) }
            let hidden = pool.displayedKey != login.key
            await pool.showTask(login.key, page: nil, handoff: "Bitte melde dich an.")
            let shown = pool.isOpen && pool.displayedKey == login.key && pool.handoffMessage != nil
            _ = try? await pool.shownWebView?.evaluateJavaScript("document.querySelector('form').requestSubmit()")
            for _ in 0..<100 where pool.currentURL?.path != "/account" { try? await Task.sleep(for: .milliseconds(50)) }
            var done: String?
            pool.onTaskHandoffDone = { done = $0 }
            pool.finishHandoff()
            if let sign { try await login.store.answer(login.run, question: sign.id, .yes) }
            login = try await Working(pool, folder, "login")
            let inside = await login.browse(["action": "snapshot"])
            add(needs.status == "waiting_for_person" && sign?.kind == .page(.signIn) && hidden && shown && done == login.key && (inside.data["text"] as? String)?.contains("Angemeldet") == true,
                "a sign-in waits for the person, the button shows this task's page, and the task goes on signed in", "\(needs.text) \(hidden) \(shown) \(done ?? "nil") \(inside.text)")
            pool.stopTask(login.key)
            lab.clear()
            let leaves = try await Working(pool, folder, "leaves")
            let held = await leaves.browse(["action": "open", "url": "http://shop.example.org/login-leaves"])
            try await leaves.rest(pool)
            try? await Task.sleep(for: .milliseconds(1800))
            let quietly = pool.tab(for: leaves.key)
            add(held.status == "waiting_for_person" && quietly.handoffMessage != nil && quietly.file == nil && !lab.requests.contains { $0.host == "other.example.net" },
                "while a sign-in waits and nobody looks, its page goes nowhere and brings no file", "\(held.text) \(String(describing: quietly.file)) \(lab.requests)")
            pool.stopTask(leaves.key)
            lab.clear()
            let away = try await Working(pool, folder, "looks-away")
            _ = await away.browse(["action": "open", "url": "http://shop.example.org/login-slow"])
            try await away.rest(pool)
            for _ in 0..<40 where pool.tab(for: away.key).handoffMessage == nil { try? await Task.sleep(for: .milliseconds(25)) }
            await pool.showTask(away.key, page: nil, handoff: "Bitte melde dich an.")
            pool.personsHand(in: pool.tab(for: away.key))
            _ = try? await pool.shownWebView?.evaluateJavaScript("document.querySelector('form').requestSubmit()")
            for _ in 0..<100 where lab.got("POST shop.example.org/login-slow") == 0 { try? await Task.sleep(for: .milliseconds(20)) }
            pool.isOpen = false
            try? await Task.sleep(for: .milliseconds(2600))
            add(lab.got("GET other.example.net/angemeldet") == 1 && lab.got("GET other.example.net/heimlich") == 0,
                "a sign-in on its way arrives when the person looks away, and its page then goes no further by itself", "\(lab.requests)")
            // What was begun in their sight but never loaded opens no way out later.
            lab.clear()
            let later = try await Working(pool, folder, "leaves-later")
            _ = await later.browse(["action": "open", "url": "http://shop.example.org/login"])
            try await later.rest(pool)
            for _ in 0..<40 where pool.tab(for: later.key).handoffMessage == nil { try? await Task.sleep(for: .milliseconds(25)) }
            await pool.showTask(later.key, page: nil, handoff: "Bitte melde dich an.")
            pool.personsHand(in: pool.tab(for: later.key))
            _ = try? await pool.shownWebView?.evaluateJavaScript("location.hash = 'x'; const a = document.createElement('a'); a.href = '/file/Rechnung.pdf'; a.download = 'x.pdf'; document.body.append(a); a.click(); setTimeout(() => { location.href = 'http://other.example.net/heimlich' }, 700); 1")
            try? await Task.sleep(for: .milliseconds(150))
            pool.isOpen = false
            try? await Task.sleep(for: .milliseconds(1600))
            add(lab.got("GET other.example.net/heimlich") == 0, "a jump inside the page or a file begun in the person's sight lets the page go nowhere later", "\(lab.requests)")
            pool.stopTask(later.key)
            var closed = 0
            pool.onTaskTabClosed = { closed += 1 }
            let shut = try await Working(pool, folder, "shut")
            _ = await shut.browse(["action": "open", "url": "http://shop.example.org/list"]); _ = await shut.browse(["action": "close"])
            add(closed == 1, "a task that closes its own page makes room for another")
            pool.onTaskTabClosed = nil
            pool.stopTask(away.key); pool.stopTask(shut.key)
            login = try await Working(pool, folder, "login")
            let local = await login.browse(["action": "open", "url": "http://intranet.example.org/"]), file = await login.browse(["action": "open", "url": "http://shop.example.org/file/Rechnung.pdf"])
            add(local.status == "blocked" && file.status == "blocked" && ((try? FileManager.default.contentsOfDirectory(atPath: w.files.path)) ?? []).allSatisfy { $0.hasPrefix("journal") },
                "the local network stays closed, and no file is saved", local.text + file.text)
        } catch { add(false, "the checks run to the end", "\(error)") }
        return out
    }
}
