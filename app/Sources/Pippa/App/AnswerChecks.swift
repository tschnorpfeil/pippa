import AppKit
import PiRPC
import PippaCore
import SwiftUI

/// Also run by `Pippa --check-approvals`: a running answer in the real chat window, off screen. Its text grows at the
/// end only, the reader's place is theirs, and nothing is missing when the answer ends or nobody was looking.
@MainActor
enum AnswerChecks {
    static func run() async -> Int32 {
        var failures: Int32 = 0
        func check(_ ok: Bool, _ name: String) {
            print("\(ok ? "PASS" : "FAIL") answer: \(name)")
            if !ok { failures += 1 }
        }
        defer { AnswerFlow.showsEverywhere = false; Snapshots.reset() }
        await arriving(check)
        await hidden(check)
        return failures == 0 ? 0 : 1
    }

    /// The chat window with one question and the answer to it.
    @MainActor
    final class Stage {
        let window: NSWindow
        let chat = ChatModel.shared

        init(_ messages: [ChatMessage], answering: Bool, width: CGFloat = 1000, height: CGFloat = 700) {
            Snapshots.reset()
            chat.showSample([Conversation(id: "check", title: "Check", updated: Date(), messages: messages)], current: "check",
                            answering: answering, writing: answering)
            window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: width, height: height),
                              styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            // Without animations: with the display off macOS never finishes one.
            window.contentView = NSHostingView(rootView: ChatView(chat: chat, setup: .shared).transaction {
                $0.animation = nil
                $0.disablesAnimations = true
            })
            window.setContentSize(NSSize(width: width, height: height))
            window.orderFrontRegardless()
        }

        func close() { window.orderOut(nil); window.contentView = nil; Approvals.shared.dismiss("chat") }

        func views<V: NSView>(_ type: V.Type = V.self, in root: NSView? = nil) -> [V] {
            guard let root = root ?? window.contentView?.superview else { return [] }
            return ((root as? V).map { [$0] } ?? []) + root.subviews.flatMap { views(type, in: $0) }
        }

        var texts: [AnswerTextView] { views(AnswerTextView.self) }
        var text: String { texts.map(\.string).joined(separator: "\n") }
        var scroll: NSScrollView? { views(AnswerBodyView.self).first?.enclosingScrollView }
        var top: CGFloat { scroll?.contentView.bounds.minY ?? -1 }
        /// How much of the conversation is below the window.
        var below: CGFloat {
            guard let scroll, let document = scroll.documentView else { return -1 }
            return document.frame.height + scroll.contentInsets.bottom - scroll.contentView.bounds.maxY
        }

        func type(_ words: String) { chat.apply(.textDelta(words), in: "check") }

        func wait(_ seconds: Double = 0.4) async { try? await Task.sleep(for: .seconds(seconds)); window.contentView?.layoutSubtreeIfNeeded() }

        func holds(_ expected: () -> Bool) async -> Bool {
            for _ in 0..<60 {
                if expected() { return true }
                try? await Task.sleep(for: .milliseconds(50))
                window.contentView?.layoutSubtreeIfNeeded()
            }
            return expected()
        }

        /// The person's own scrolling: the wheel tells SwiftUI that someone scrolls; off screen, where no display
        /// drives it, the way itself is made here.
        func scrollUp(_ distance: CGFloat) {
            guard let scroll, let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 1, wheel2: 0, wheel3: 0),
                  let event = NSEvent(cgEvent: wheel) else { return }
            scroll.scrollWheel(with: event)
            scroll.contentView.scroll(to: NSPoint(x: 0, y: scroll.contentView.bounds.minY - distance))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }

    private static let sentence = "Die Hausverwaltung nennt eine Nachzahlung von **184,37 €**, zahlbar innerhalb von vier Wochen nach dem Zugang der Abrechnung. "

    private static func arriving(_ check: (Bool, String) -> Void) async {
        AnswerFlow.showsEverywhere = true
        let stage = Stage([ChatMessage(role: .user, text: "Was steht in der Abrechnung?"), ChatMessage(role: .assistant, text: "")], answering: true)
        defer { stage.close() }
        await stage.wait(1.2)
        var redraws = 0
        ChatView.redrawnForCheck = { redraws += 1 }
        defer { ChatView.redrawnForCheck = nil }
        for _ in 0..<10 { stage.type(sentence); await stage.wait(0.05) }
        check(await stage.holds { stage.text.contains("184,37") && !stage.text.contains("*") }, "words arrive styled")
        check(redraws <= 1, "new words do not redraw the window (\(redraws) times for 10 pieces)")

        // A long answer: the end stays in view.
        let glidesBefore = PageGlide.started
        for _ in 0..<24 { stage.type("\n\n" + sentence + sentence); await stage.wait(0.03) }
        await stage.wait(0.8)
        let glides = PageGlide.started - glidesBefore
        check(stage.top > 200 && stage.below <= 1, "at the end, a running answer moves on with its words (\(Int(stage.top)) down, \(Int(stage.below)) below)")
        check(Theme.reduceMotion || (3...12).contains(glides), "it moves on page by page, not with every line (\(glides) times)")

        if let page = stage.scroll?.documentView?.layer, let root = stage.window.contentView?.layer {
            // Down the page and a layer moved by a positive distance are the same direction: it glides up from below.
            let start = page.convert(CGPoint(x: 0, y: 100), to: root), further = page.convert(CGPoint(x: 0, y: 110), to: root)
            CATransaction.begin(); CATransaction.setDisableActions(true)
            page.position.y += 10
            let moved = page.convert(CGPoint(x: 0, y: 100), to: root)
            page.position.y -= 10
            CATransaction.commit()
            check(abs((moved.y - start.y) - (further.y - start.y)) < 0.01 && moved.y != start.y, "the page glides up from below")
        }

        // A selection stays while more comes in, and it spans paragraphs.
        guard let first = stage.texts.first else { return check(false, "the answer is one text") }
        first.setSelectedRange(NSRange(location: 10, length: 1500))
        let selected = first.selectedText
        check(stage.texts.count == 1 && selected.contains("\n"), "a selection runs across paragraphs")
        stage.scrollUp(120)
        await stage.wait(0.3)
        check(stage.below > 60, "the wheel scrolls up at once (\(Int(stage.below)) above the end)")
        // A step she takes meanwhile draws the conversation anew.
        stage.chat.apply(.toolStarted(id: "s1", name: "calendar_read", arguments: "{}", parent: nil), in: "check")
        await stage.wait(0.3)
        check(stage.below > 60, "a new step does not bring the end back")
        let place = stage.top, height = stage.scroll?.documentView?.frame.height ?? 0
        for _ in 0..<12 { stage.type("\n\n" + sentence + sentence); await stage.wait(0.05) }
        await stage.wait(0.8)
        check((stage.scroll?.documentView?.frame.height ?? 0) > height + 200 && abs(stage.top - place) < 1,
              "scrolled up, the text stays where it is while more comes in (\(Int(place)) → \(Int(stage.top)))")
        check(first.selectedText == selected, "the selection stays while more comes in")

        // The end: everything is there, nothing moves.
        stage.type(" Und das ist der letzte Satz")
        let whole = MarkdownBlock.parse(stage.chat.current?.messages.last?.text ?? "").count
        stage.chat.showEndForCheck()
        await stage.wait(0.1)
        check(stage.text.hasSuffix("Und das ist der letzte Satz") && whole > 20, "when the answer ends, all of it is there")
        await stage.wait(0.5)
        check(abs(stage.top - place) < 1, "when the answer ends, the text does not move (\(Int(place)) → \(Int(stage.top)))")
    }

    private static func hidden(_ check: (Bool, String) -> Void) async {
        // Off screen macOS calls the window hidden, as behind another one.
        AnswerFlow.showsEverywhere = false
        let stage = Stage([ChatMessage(role: .user, text: "Was steht in der Abrechnung?"), ChatMessage(role: .assistant, text: "")], answering: true)
        defer { stage.close() }
        await stage.wait(1.0)
        check(!stage.window.occlusionState.contains(.visible), "a window off screen counts as hidden")
        stage.type(String(repeating: sentence, count: 4))
        await stage.wait(0.7)
        stage.type(String(repeating: sentence, count: 4))
        AnswerFlow.showsEverywhere = true
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: stage.window)
        let shown = stage.text.components(separatedBy: "184,37").count - 1
        check(shown == 8, "back in sight, all that came in meanwhile is there at once (\(shown) of 8)")
        stage.type(" [Quelle](https://example.org/lang")
        await stage.wait(0.6)
        check(stage.text.hasSuffix("Quelle") && !stage.text.contains("example.org"), "an address being typed is not shown")
        stage.chat.showEndForCheck()
        await stage.wait(0.1)
        check(stage.text.contains("[Quelle](https://example.org/lang"), "stopped in the middle, the text is what came in")
    }
}
