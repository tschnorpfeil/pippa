import Foundation
import PippaCore

/// Whose page it is: one opened before the first question goes with it, and none outlives its conversation.
extension BrowserChecks {
    static func conversations(_ lab: BrowserLab, _ folder: URL) async -> [(Bool, String)] {
        var out: [(Bool, String)] = []
        func add(_ isRight: Bool, _ name: String, _ detail: @autoclosure () -> String = "") { if !isRight { print("  \(name): \(detail().prefix(700))") }; out.append((isRight, name)) }
        func until(_ done: () -> Bool) async { for _ in 0..<160 where !done() { try? await Task.sleep(for: .milliseconds(50)) } }
        let chat = ChatModel.shared, own = chat.browser, pi = chat.piSender
        Snapshots.reset()
        defer { chat.browser = own; chat.piSender = pi; chat.composer = ShareComposer(); Snapshots.reset() }

        for leaves in [false, true] {
            let w = BrowserLabWorld(lab, files: folder.appendingPathComponent("first-\(leaves)")), pool = w.pool
            /// As the window does it.
            func follow() { pool.selectConversation(chat.currentID) }
            chat.browser = pool
            chat.showSample([Conversation(id: "other", title: "Other", updated: Date(), messages: [ChatMessage(role: .user, text: "Hallo")])], current: nil, answering: false)
            var seen: BrowserLabWorld.Result?
            chat.piSender = { question, _, emit in
                w.nextAnswer(in: question.conversation)
                seen = await w.browse(["action": "snapshot"])
                pool.endWork()
                emit(.textDelta("Gut."))
            }
            follow()
            for page in ["list?page=1", "lazy"] {
                await pool.navigateManually("http://shop.example.org/" + page)
                await until { pool.hasPage && !pool.isLoading && pool.currentURL?.absoluteString.hasSuffix(page) == true }
            }
            let tab = pool.tab(for: nil), view = tab.webView
            _ = try? await view?.evaluateJavaScript("scrollTo(0, 300)")
            if let view { tab.filledIn[ObjectIdentifier(view)] = ["IBAN"] }
            tab.refused = [URL(string: "http://shop.example.org/konto")!]
            chat.askAboutPage("shop.example.org")
            // A look at another conversation before it is sent.
            if leaves {
                let field = chat.draft
                chat.select("other"); follow()
                let elsewhere = pool.currentURL
                if let draft = chat.conversations.first(where: { $0.id != "other" }) { chat.select(draft.id) }
                follow()
                add(elsewhere == nil && chat.draft == field && pool.currentURL?.path() == "/lazy", "a page beside an unsent question waits with it", "\(String(describing: elsewhere)) \(String(describing: pool.currentURL))")
            }
            chat.send()
            follow()
            await until { !chat.isAnswering }
            let id = chat.currentID, place = try? await view?.evaluateJavaScript("scrollY") as? Double
            let isSame = view != nil && pool.shownWebView === view && pool.tab(for: id) === tab
            add(isSame && pool.currentURL?.path() == "/lazy" && pool.canGoBack && place == 300 && view.map { tab.filledIn[ObjectIdentifier($0)] } == ["IBAN"] && tab.refused.count == 1
                && pool.tabItems.map(\.id) == [id], "the page goes with the first question\(leaves ? " after a look elsewhere" : ""), as it stands: the way back, the place, what was filled in and refused", "\(id ?? "nil") \(isSame) \(place ?? -1) \(pool.tabItems)")
            add(seen?.done == true && seen?.text.contains("Eintrag") == true, "and Pippa finds it there", seen?.text ?? "nothing")
            chat.newConversation(); follow()
            add(pool.currentURL == nil && !pool.hasPage && pool.tabItems.map(\.id) == [id], "the next new conversation begins without it", "\(String(describing: pool.currentURL)) \(pool.tabItems)")
        }

        // Stop ends the answer at once, a step in a slow page a little later. The conversation may be gone by then.
        let w = BrowserLabWorld(lab, files: folder.appendingPathComponent("gone")), pool = w.pool
        chat.browser = pool
        chat.showSample([Conversation(id: "lab", title: "Lab", updated: Date(), messages: [ChatMessage(role: .user, text: "Hallo")])], current: "lab", answering: false)
        await w.open("http://shop.example.org/list?page=1")
        let tab = w.tab, step = Task { @MainActor in await w.browse(["action": "open", "url": "http://shop.example.org/slow"]) }
        await until { tab.modelActions > 0 && tab.isLoading }
        w.turn.cancelWrites(); w.turns.end(w.turn); pool.endWork()
        let isBusy = tab.modelActions > 0
        chat.delete("lab")
        _ = await step.value
        await until { tab.modelActions == 0 }
        add(isBusy && pool.tabItems.isEmpty && pool.tabs["lab"] == nil && tab.webView == nil, "a conversation deleted right after Stop takes its page along, also one a step was still in", "\(isBusy) \(pool.tabItems) \(tab.webView == nil)")
        return out
    }
}
