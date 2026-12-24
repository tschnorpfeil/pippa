import AppKit
import PippaCore
import PiRPC

/// A question from Pippa with a field of its own, arriving while the keyboard is somewhere else.
extension KeyboardChecks {
    static func cards(_ check: (Bool, String) -> Void, _ stage: SidePanelChecks.Stage, _ chat: ChatModel, type: (String) -> Void, enter: () -> Void, escape: () -> Void) async {
        let palette = PaletteModel.shared, approvals = Approvals.shared
        var given: [String: PiUIResponse] = [:]
        // The person at this Mac may be typing elsewhere.
        let ownKeys = FreeKeyboard.sinceLastKey
        FreeKeyboard.sinceLastKey = { 60 }
        defer { FreeKeyboard.sinceLastKey = ownKeys }
        func ask(_ id: String, _ method: String) async {
            Task { given[id] = await approvals.ask(PiUIRequest(id: id, method: method, title: method == "password" ? "The password of Vertrag.pdf" : "Which flat is it?", message: "")) }
            _ = await stage.holds { approvals.questions.contains { $0.id == id } }
            // Longer than a card waits before it looks for the keyboard.
            try? await Task.sleep(for: .milliseconds(600))
        }
        func done(_ id: String) async {
            approvals.answer(id, .cancelled)
            _ = await stage.holds { given[id] != nil && approvals.questions.isEmpty }
        }
        func answered(_ id: String) -> String { given[id].map { "\($0)" } ?? "open" }
        for method in ["input", "editor", "password"] {
            // Under ⌘K, in the middle of a word.
            chat.showSample(sample, current: "k1", answering: true)
            chat.composer = ShareComposer()
            palette.open()
            _ = await stage.holds { palette.isOpen && stage.window.firstResponder is NSTextView }
            type("ueber")
            _ = await stage.holds { palette.query == "ueber" }
            await ask("k-\(method)", method)
            type("weisnug")
            check(await stage.holds { palette.isOpen && palette.query == "ueberweisnug" }, "a card with a field (\(method)) that arrives under ⌘K leaves the search its keyboard: “\(palette.query)”")
            enter()
            check(await stage.holds { given["k-\(method)"] == nil }, "and Return there is no answer to it: \(answered("k-\(method)"))")
            if palette.isOpen { escape() }
            _ = await stage.holds { !palette.isOpen }
            await done("k-\(method)")

            // In the middle of a question.
            chat.showSample(sample, current: "k1", answering: true)
            chat.composer = ShareComposer()
            chat.composerFocus += 1
            _ = await stage.holds { stage.window.firstResponder is NSTextView && chat.composer.isEmpty }
            type("Und die")
            _ = await stage.holds { chat.draft == "Und die" }
            await ask("d-\(method)", method)
            type(" Miete")
            check(await stage.holds { chat.draft == "Und die Miete" && given["d-\(method)"] == nil }, "nor from a question being written (\(method)): “\(chat.draft)” \(answered("d-\(method)"))")
            chat.composer = ShareComposer()
            await done("d-\(method)")

            // Nothing else has it.
            chat.showSample(sample, current: "k1", answering: true)
            chat.composer = ShareComposer()
            stage.window.makeFirstResponder(nil)
            await ask("f-\(method)", method)
            _ = await stage.holds { stage.window.firstResponder is NSTextView }
            type("Buche 7")
            enter()
            check(await stage.holds { answered("f-\(method)").contains("Buche 7") } && chat.draft.isEmpty, "a card (\(method)) takes the keyboard when nothing else has it: \(answered("f-\(method)")) “\(chat.draft)”")
            await done("f-\(method)")
        }
        // From the empty question field too, but not a moment after a key.
        chat.showSample(sample, current: "k1", answering: true)
        chat.composer = ShareComposer()
        chat.composerFocus += 1
        _ = await stage.holds { stage.window.firstResponder is NSTextView && chat.composerHasKeyboard }
        FreeKeyboard.sinceLastKey = { 0.4 }
        await ask("late", "password")
        type("x")
        check(await stage.holds { chat.draft == "x" }, "a card waits while a key was pressed a moment ago: “\(chat.draft)”")
        chat.composer = ShareComposer()
        FreeKeyboard.sinceLastKey = { 60 }
        try? await Task.sleep(for: .milliseconds(600))
        type("Geheim"); enter()
        check(await stage.holds { answered("late").contains("Geheim") } && chat.draft.isEmpty, "then takes it from the empty question field, so a password is not typed into the chat: \(answered("late")) “\(chat.draft)”")
        await done("late")
        check(!NSApp.windows.contains { $0.isVisible && $0.frameAutosaveName == "PippaChat" }, "none of these questions brought Pippa's own window in front of the person")
    }
}
