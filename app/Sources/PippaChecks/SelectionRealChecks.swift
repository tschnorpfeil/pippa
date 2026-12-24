import AppKit
import PippaCore

// Selected text and Replace through `SystemSelectionAccess`, in a test app of its own (scripts/check-selection.sh,
// scripts/selection-test/). It knows that one process and asks no other.

/// The test app, driven over its standard input.
private final class Testapp {
    private let process = Process(), commands = Pipe(), answers = Pipe()
    private var rest = Data()
    static let bundleID = "test.pippa.selection"
    var app: FrontApp { FrontApp(name: "Testapp", bundleID: Self.bundleID, pid: process.processIdentifier) }

    init?(_ bundle: URL) {
        process.executableURL = bundle.appendingPathComponent("Contents/MacOS/Testapp")
        process.standardInput = commands
        process.standardOutput = answers
        guard (try? process.run()) != nil, tell("reset") != nil else { return nil }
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

    func quit() { if process.isRunning { process.terminate() } }
}

/// 0: all passed, 1: a check failed, 2: could not run.
@MainActor
func runSelectionRealChecks(_ bundle: URL) -> Int32 {
    let access = SystemSelectionAccess(), desk = SelectionDesk(access, answers: [Testapp.bundleID: true])
    guard access.isAllowed else {
        print("Not run: the app this runs in has no Accessibility permission (System Settings → Privacy & Security → Accessibility).")
        return 2
    }
    guard !access.isSecureInput else { print("Not run: some app holds secure keyboard entry, so nothing may be read."); return 2 }
    guard let test = Testapp(bundle) else { print("Not run: the test app did not start."); return 2 }
    defer { test.quit() }
    usleep(500_000)
    var failed = 0
    func check(_ name: String, _ ok: Bool, _ found: @autoclosure () -> Any) {
        print("\(ok ? "PASS" : "FAIL") \(name)\(ok ? "" : "\n     found: \(found())")")
        if !ok { failed += 1 }
    }
    let sentence = "A made-up sentence that is much longer than it needs to be.", short = "A shorter made-up sentence."
    let page = "Hello.\n\(sentence)\nRegards"
    func read() -> SelectionDesk.Reading { desk.read(test.app, focused: access.focused(in: test.app)) }
    func selected(_ view: String, _ range: NSRange) -> SelectionDesk.Reading {
        test.tell("reset"); test.tell("focus \(view)"); test.tell("select \(range.location) \(range.length)")
        return read()
    }
    let place = (page as NSString).range(of: sentence)

    let first = selected("text", place)
    guard case .text(let text) = first else {
        check("the selected sentence of a text is read", false, first)
        return 1
    }
    check("the selected sentence of a text is read, and the app says that it can be replaced",
          text.text == sentence && text.placing == .possible(formatted: false), text)
    var done = desk.replace(text, with: short)
    check("Replace changes exactly the selection", { if case .done = done { true } else { false } }() && test.tell("text text") == "Hello.\n\(short)\nRegards", (done, test.tell("text text") ?? ""))
    test.tell("undo")
    check("⌘Z in the app brings the old text back", test.tell("text text") == page, test.tell("text text") ?? "")

    if case .text(let text) = selected("text", place), case .done(let placed) = desk.replace(text, with: short) {
        let undone = desk.undo(placed)
        check("Pippa's own Undo brings the old text back", undone == .done && test.tell("text text") == page, (undone, test.tell("text text") ?? ""))
    } else { check("Pippa's own Undo brings the old text back", false, "nothing was replaced") }

    if case .text(let text) = selected("text", place), case .done(let placed) = desk.replace(text, with: short) {
        test.tell("undo"); test.tell("focus text"); test.tell("select 0 0"); test.tell("type Oh.")
        let undone = desk.undo(placed), now = test.tell("text text") ?? ""
        check("Undo leaves a text alone that was changed since", undone == .changed && now.hasPrefix("Oh.") && now.contains(sentence), (undone, now))
    }

    // Each with a selection of its own: after the first one the others would be refused for that reason alone.
    for (name, command) in [("another selection", "select 0 5"), ("another field", "focus field"), ("another window of the same app", "window second")] {
        guard case .text(let text) = selected("text", place) else { check("\(name): nothing is written", false, "nothing was read"); continue }
        test.tell(command)
        done = desk.replace(text, with: short)
        check("\(name): nothing is written", done == .changed && test.tell("text text") == page, (done, test.tell("text text") ?? ""))
        test.tell("window first")
    }
    if case .text(let text) = selected("text", place), case .done(let placed) = desk.replace(text, with: short) {
        test.tell("window second")
        let elsewhere = desk.undo(placed), left = test.tell("text text")
        test.tell("window first"); test.tell("focus text")
        let undone = desk.undo(placed)
        check("Undo in another window changes nothing, and works once the person is back",
              elsewhere == .elsewhere && left == "Hello.\n\(short)\nRegards" && undone == .done && test.tell("text text") == page, (elsewhere, left ?? "", undone, test.tell("text text") ?? ""))
    } else { check("Undo in another window changes nothing, and works once the person is back", false, "nothing was replaced") }

    // As with the open island: a panel of another process has the keyboard, the app stays in front.
    NSApplication.shared.setActivationPolicy(.accessory)
    if case .text(let text) = selected("text", place) {
        let panel = KeyPanel(contentRect: NSRect(x: 20, y: 20, width: 80, height: 30), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.makeKeyAndOrderFront(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        let key = panel.isKeyWindow
        // Replace gives it back first, as the island does.
        panel.orderOut(nil)
        done = desk.replace(text, with: short)
        check("once Pippa's own panel has given the keyboard back, the selection is still the same and can be replaced",
              key && { if case .done = done { true } else { false } }() && test.tell("text text") == "Hello.\n\(short)\nRegards", ("panel had the keyboard: \(key)", done))
    } else { check("once Pippa's own panel has given the keyboard back, the selection is still the same and can be replaced", false, "nothing was read") }

    let line = selected("field", NSRange(location: 0, length: 8))
    if case .text(let text) = line {
        done = desk.replace(text, with: "A line")
        check("a one-line field is read and replaced", text.isSingleLine && text.text == "One line" && test.tell("text field") == "A line that could be shorter.", (text, done, test.tell("text field") ?? ""))
        test.tell("undo")
        check("⌘Z works there too", test.tell("text field") == "One line that could be shorter.", test.tell("text field") ?? "")
    } else { check("a one-line field is read and replaced", false, line) }

    test.tell("focus secret")
    let secret = read()
    check("a password field is never read", secret == .secret, secret)

    let fixed = selected("fixed", NSRange(location: 0, length: 6))
    if case .text(let text) = fixed {
        done = desk.replace(text, with: "x")
        check("a text nobody can change is read, and Replace is not offered", text.placing == .notAllowed && done == .notAllowed, (text, done))
    } else { check("a text nobody can change is read, and Replace is not offered", false, fixed) }

    // A web page: what Pippa says about it has to be what the page itself says stands there.
    test.tell("reset"); test.tell("focus web")
    usleep(300_000)
    let sentenceThere = "A web page with a sentence that could be shorter.", web = read()
    if case .text(let text) = web {
        done = desk.replace(text, with: short)
        usleep(300_000)
        let now = test.tell("text web") ?? "", old = sentenceThere, isTrue = switch done {
        case .done: now == short
        case .notAllowed, .ignored, .changed: now == old
        case .same: false
        // She may be unsure, but not when the page is as it was or as it should be.
        case .unclear: now != old && now != short
        }
        check("a web page: its selection is read, and what Pippa says about Replace is what the page shows", text.text.trimmingCharacters(in: .whitespacesAndNewlines) == old && isTrue, (text, done, now))
        print("     a web page: placing \(text.placing), Replace said \(done)")
    } else { check("a web page: its selection is read, and what Pippa says about Replace is what the page shows", false, web) }

    print(failed == 0 ? "Selection checks passed." : "\(failed) selection check(s) failed.")
    return failed == 0 ? 0 : 1
}

private final class KeyPanel: NSPanel { override var canBecomeKey: Bool { true } }
