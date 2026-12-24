import AppKit
import PippaCore

/// `Pippa --check-selection <app> <other app>` (scripts/check-selection.sh): from the shortcut to Undo in the real island and
/// through macOS itself, in two invented apps (scripts/selection-test/). It knows those two processes and asks no other.
@MainActor
enum SelectionRealChecks {
    private struct NoEvents: IslandEventSource { func events(in interval: DateInterval) async -> [IslandEvent] { [] } }

    /// One of the invented apps, driven over its standard input.
    private final class Testapp {
        private let process = Process(), commands = Pipe(), answers = Pipe()
        private var rest = Data()
        let app: FrontApp
        var running: NSRunningApplication? { NSRunningApplication(processIdentifier: app.pid) }

        init?(_ bundle: URL) {
            process.executableURL = bundle.appendingPathComponent("Contents/MacOS/Testapp")
            process.standardInput = commands
            process.standardOutput = answers
            guard (try? process.run()) != nil else { return nil }
            app = FrontApp(name: "Testapp", bundleID: Bundle(url: bundle)?.bundleIdentifier ?? "", pid: process.processIdentifier)
            guard tell("reset") != nil else { quit(); return nil }
        }

        /// The app's answer, `nil` after five seconds without one.
        @discardableResult
        func tell(_ command: String) -> String? {
            commands.fileHandleForWriting.write(Data((command + "\n").utf8))
            let descriptor = answers.fileHandleForReading.fileDescriptor, end = Date().addingTimeInterval(5)
            while Date() < end {
                if let line = rest.firstIndex(of: 10) {
                    let answer = String(decoding: rest[rest.startIndex..<line], as: UTF8.self)
                    rest = Data(rest[rest.index(after: line)...])
                    guard answer.hasPrefix("done ") else { continue }
                    return (try? JSONDecoder().decode([String].self, from: Data(answer.dropFirst(5).utf8)))?.first
                }
                var poll = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
                if Foundation.poll(&poll, 1, 100) > 0 { rest.append(answers.fileHandleForReading.availableData) }
            }
            return nil
        }

        func quit() { if process.isRunning { process.terminate(); process.waitUntilExit() } }
    }

    /// 0: all passed, 1: a check failed, 2: could not run.
    static func run(_ bundles: [URL]) async -> Int32 {
        func notRun(_ why: String) -> Int32 { print("Not run: \(why)"); return 2 }
        let access = SystemSelectionAccess()
        guard access.isAllowed else { return notRun("the app this runs in has no Accessibility permission (System Settings → Privacy & Security → Accessibility).") }
        guard !access.isSecureInput else { return notRun("some app holds secure keyboard entry, so nothing may be read.") }
        guard bundles.count == 2, let other = Testapp(bundles[1]), var test = Testapp(bundles[0]) else { return notRun("the test apps did not start.") }
        defer { test.quit(); other.quit() }

        NSApp.setActivationPolicy(.accessory)
        UserDefaults.standard.setVolatileDomain(["showsPill": true], forName: UserDefaults.argumentDomain)
        IslandActivities.shared.source = NoEvents()
        SetupModel.shared.showForSnapshot(.ready(adoptedFrom: nil))
        SettingsModel.shared.showForSnapshot(InferenceSettings())
        ProactivityCoordinator.shared.configureForSnapshot(enabled: false)
        let island = Island.shared, chat = ChatModel.shared, model = IslandSelection.shared
        island.start()
        guard let presenter = island.presenter, presenter.placement != nil else { return notRun("no display for the island.") }
        var started: String?
        chat.startForCheck = { id, _, _ in started = id }

        func until(_ done: () -> Bool) async { for _ in 0..<300 where !done() { try? await Task.sleep(for: .milliseconds(10)) } }
        func isFront(_ app: Testapp) -> Bool { NSWorkspace.shared.frontmostApplication?.processIdentifier == app.app.pid }
        test.tell("front")
        await until { isFront(test) }
        guard isFront(test) else { return notRun("the test app did not come to the front.") }

        var failed = 0
        func check(_ name: String, _ ok: Bool, _ found: @autoclosure () -> Any) {
            print("\(ok ? "PASS" : "FAIL") \(name)\(ok ? "" : "\n     found: \(found())")")
            if !ok { failed += 1 }
        }
        let sentence = "A made-up sentence that is much longer than it needs to be.", short = "A shorter made-up sentence."
        let page = "Hello.\n\(sentence)\nRegards", new = "Hello.\n\(short)\nRegards"
        let place = (page as NSString).range(of: sentence)
        var isPlaced: Bool { if case .placed = model.note { true } else { false } }

        /// Something selected in the app, the shortcut, a yes, one of the buttons and the answer: what is left is Replace.
        func offer(_ view: String, _ range: NSRange?, _ text: String = short) async -> SelectedText? {
            presenter.close(animated: false)
            model.show(.nothing)
            chat.showSample([], current: nil, answering: false)
            test.tell("reset"); test.tell("front"); test.tell("focus \(view)")
            if let range { test.tell("select \(range.location) \(range.length)") }
            try? await Task.sleep(for: .milliseconds(300))
            island.ask(front: test.running)
            await until { model.asksAboutApp }
            model.mayRead(true)
            await until { model.offered != nil }
            guard let selection = model.offered else { return nil }
            model.run(.shorten)
            guard let id = started else { return nil }
            let answer = ChatMessage(role: .assistant, text: "```draft\n\(text)\n```")
            chat.showSample([Conversation(id: id, title: "", updated: Date(), messages: [ChatMessage(role: .user, text: "?"), answer])], current: id, answering: false)
            island.showForSnapshot(.rest, fresh: answer.id)
            await until { model.seen == text && presenter.panel.isKeyWindow }
            return presenter.panel.isKeyWindow ? selection : nil
        }
        func replace(_ text: String = short) async { model.replace(with: text); await until { !model.isBusy } }
        func undo() async { model.undo(); await until { !model.isBusy } }

        if await offer("text", place) != nil {
            await replace()
            check("Replace: the island gives the keyboard back and changes exactly the selection", isPlaced && test.tell("text text") == new && test.tell("key") == "yes",
                  (model.note as Any, test.tell("text text") ?? "", test.tell("key") ?? ""))
            test.tell("undo")
            check("⌘Z in the app brings the old text back", test.tell("text text") == page, test.tell("text text") ?? "")
        } else { check("Replace: the island gives the keyboard back and changes exactly the selection", false, (model.reading, presenter.panel.isKeyWindow)) }

        if await offer("text", place) != nil {
            await replace()
            await undo()
            check("Pippa's own Undo brings the old text back", model.note == .undone(app: test.app.name) && test.tell("text text") == page, (model.note as Any, test.tell("text text") ?? ""))
        } else { check("Pippa's own Undo brings the old text back", false, model.reading) }

        if await offer("text", place) != nil {
            await replace()
            test.tell("undo"); test.tell("select 0 0"); test.tell("type Oh.")
            await undo()
            let now = test.tell("text text") ?? ""
            check("Undo leaves a text alone that was changed since", model.note == .problem(.undoChanged(app: test.app.name, old: sentence)) && now.hasPrefix("Oh.") && now.contains(sentence), (model.note as Any, now))
        } else { check("Undo leaves a text alone that was changed since", false, model.reading) }

        // Each with a selection of its own: after the first one the others would be refused for that reason alone.
        for (name, leave) in [("another selection", { test.tell("select 0 5") }), ("another field", { test.tell("focus field") }), ("another window of the same app", { test.tell("window second") }),
                              ("another app", { other.tell("front") })] as [(String, () -> String?)] {
            guard await offer("text", place) != nil else { check("\(name): nothing is written", false, model.reading); continue }
            _ = leave()
            if name == "another app" { await until { isFront(other) } }
            let away = name != "another app" || isFront(other)
            await replace()
            check("\(name): nothing is written", away && model.note == .problem(.changed) && test.tell("text text") == page, (away, model.note as Any, test.tell("text text") ?? ""))
            test.tell("window first"); test.tell("front")
            await until { isFront(test) }
        }

        if await offer("text", place) != nil {
            await replace()
            test.tell("window second")
            await undo()
            let waits = model.undoable != nil && !isPlaced, left = test.tell("text text")
            test.tell("window first"); test.tell("focus text")
            await undo()
            check("Undo in another window changes nothing, and works once the person is back", waits && left == new && test.tell("text text") == page, (waits, left ?? "", model.note as Any, test.tell("text text") ?? ""))
        } else { check("Undo in another window changes nothing, and works once the person is back", false, model.reading) }

        if let line = await offer("field", NSRange(location: 0, length: 8), "A line") {
            await replace("A line")
            check("a one-line field is read and replaced", line.isSingleLine && line.text == "One line" && test.tell("text field") == "A line that could be shorter.", (line, model.note as Any, test.tell("text field") ?? ""))
        } else { check("a one-line field is read and replaced", false, model.reading) }

        // What Pippa says about a web page counts only when Replace works there, or when she says that it can't.
        let there = "A web page with a sentence that could be shorter."
        if let web = await offer("web", nil) {
            await replace()
            try? await Task.sleep(for: .milliseconds(300))
            let now = test.tell("text web") ?? "", refuses = web.placing == .notAllowed || model.note == .problem(.notAllowed(app: test.app.name))
            check("a web page: Replace works, or Pippa says that it can't", web.text.trimmingCharacters(in: .whitespacesAndNewlines) == there && (isPlaced ? now == short : refuses && now == there),
                  (web, model.note as Any, now))
            print("     a web page: \(isPlaced ? "Replace works" : "Pippa says that it can't")")
        } else { check("a web page: Replace works, or Pippa says that it can't", false, model.reading) }

        presenter.close(animated: false)
        test.tell("front")
        func read(_ view: String, _ access: SystemSelectionAccess) -> SelectionDesk.Reading {
            test.tell("reset"); test.tell("focus \(view)")
            if view != "secret" { test.tell("select 0 6") }
            return SelectionDesk(access).read(test.app, focused: access.focused(in: test.app), allowed: true)
        }
        let secret = read("secret", access), alone = read("secret", SystemSelectionAccess(secureInput: { false }))
        check("a password field is never read, also when nothing but the field itself says so", secret == .secret && alone == .secret, (secret, alone))
        let fixed = read("fixed", access)
        check("a text nobody can change is read, and Replace is not offered", { if case .text(let text) = fixed { text.placing == .notAllowed } else { false } }(), fixed)
        let codes = SelectionDesk(access).read(other.app, allowed: true)
        check("an app that says it keeps sign-in codes is refused", codes == .refused(.passwords), codes)

        if await offer("text", place) != nil {
            await replace()
            let wasPlaced = isPlaced
            test.quit()
            guard let again = Testapp(bundles[0]) else { return notRun("the test app did not start a second time.") }
            test = again
            test.tell("front")
            await until { isFront(test) }
            await undo()
            check("after the app was started anew, Undo offers the old text to copy", wasPlaced && model.note == .problem(.undoGone(app: "Testapp", old: sentence)), (wasPlaced, model.note as Any))
        } else { check("after the app was started anew, Undo offers the old text to copy", false, model.reading) }

        print(failed == 0 ? "Selection checks passed." : "\(failed) selection check(s) failed.")
        return failed == 0 ? 0 : 1
    }
}
