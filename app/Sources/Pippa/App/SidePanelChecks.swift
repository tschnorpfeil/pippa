import AppKit
import PiRPC
import PippaCore
import SwiftUI

/// Also run by `Pippa --check-approvals`: the side panel opens on the right tab, gives it back, remembers its width and
/// makes room in a small window. The window stays off screen and nothing is written to the person's settings.
@MainActor
enum SidePanelChecks {
    static func run(only part: String? = nil) async -> Int32 {
        var failures: Int32 = 0
        func check(_ ok: Bool, _ name: String) {
            print("\(ok ? "PASS" : "FAIL") side panel: \(name)")
            if !ok { failures += 1 }
        }
        if part == "questions" { await questions(check); return failures == 0 ? 0 : 1 }
        if let part { if part == "list" { await wideList(check) }; return failures == 0 ? 0 : 1 }
        choices(check)
        await window(check)
        await wideList(check)
        await conversations(check)
        await artifacts(check)
        await button(check)
        await shortWindows(check)
        await questions(check)
        await widths(check)
        receipts(check)
        return failures == 0 ? 0 : 1
    }

    private static func choices(_ check: (Bool, String) -> Void) {
        guard let defaults = CheckHome.defaults("side-panel-checks") else { return check(false, "separate settings for the checks") }
        let browser = WKBrowserSession.makeLocalPool(), artifacts = ArtifactRegistry()
        func panel() -> SidePanelModel { SidePanelModel(browser: browser, artifacts: artifacts, defaults: defaults) }
        func shown(_ panel: SidePanelModel, _ conversation: String = "a", transcript: Bool = true) -> SidePanelTab? {
            panel.shown(conversation: conversation, showsTranscript: transcript)
        }

        let model = panel()
        check(!model.isOpen && model.width == SidePanelModel.idealWidth, "closed at first")
        model.show(.details)
        check(shown(model) == .details && shown(model, transcript: false) == nil && shown(model) == .details,
              "Details shows beside a conversation, not on the start page, and is there again afterwards")
        check(defaults.bool(forKey: "contextPanel") && panel().isOpen, "the choice to show Details is remembered")

        // Pippa opens a page, or waits for a sign-in: the session decides, the panel follows.
        browser.selectConversation("a")
        browser.isOpen = true
        check(shown(model) == .browser && shown(model, transcript: false) == .browser, "the browser opens by itself, also on the start page")
        browser.isOpen = false
        check(shown(model) == .details, "when Pippa closes the page, Details comes back")
        browser.showHandoff("Sign in", conversation: nil)
        browser.isOpen = true
        model.show(.details)
        check(shown(model) == .details && !browser.isOpen, "choosing Details puts the browser away and tells the session")
        model.show(.browser)
        check(browser.isOpen && shown(model) == .browser && defaults.bool(forKey: "contextPanel"),
              "choosing the browser tells the session, and Details stays the remembered choice")
        model.close()
        check(!model.isOpen && !browser.isOpen, "closing closes the browser too")
        check(defaults.bool(forKey: "contextPanel") && panel().isOpen, "closing a page that covered Details keeps the choice to show Details")
        model.show(.details)
        model.close()
        check(!defaults.bool(forKey: "contextPanel") && !panel().isOpen, "closing Details is remembered")
        browser.isOpen = true
        browser.isOpen = false
        check(!model.isOpen, "a page that opened a closed panel closes it again")

        // The Artifact tab is there only when this conversation has something for it.
        model.show(.artifact("x"))
        check(!model.isOpen, "an unknown artifact opens nothing")
        artifacts.register(PanelArtifact(id: "x", title: "X", symbol: "chart.bar", conversation: "a"))
        artifacts.register(PanelArtifact(id: "y", title: "Y", symbol: "chart.bar", conversation: "a"))
        check(model.offered(conversation: "a", showsTranscript: true) == [.details, .artifact, .browser]
              && model.offered(conversation: "b", showsTranscript: true) == [.details, .browser], "the Artifact tab shows only where there is one")
        model.show(.artifact("x"))
        check(shown(model) == .artifact && model.artifact(in: "a")?.id == "x" && shown(model, "b") == nil, "the chosen artifact shows, in its conversation only")
        artifacts.register(PanelArtifact(id: "x", title: "X, version 2", symbol: "chart.bar", conversation: "a"))
        check(artifacts.items.map(\.title) == ["X, version 2", "Y"], "registering an artifact again replaces it")
        artifacts.forgetConversation("a")
        check(shown(model) == nil && artifacts.items.isEmpty, "a deleted conversation takes its artifacts along")
        model.toggle(shown: nil, offered: [.details, .browser])
        check(shown(model) == .details, "the button opens Details when the last tab is gone")
        model.toggle(shown: .details, offered: [.details, .browser])
        check(!model.isOpen, "the button closes the panel")

        model.remember(width: 512, limit: 760)
        check(panel().width == 512, "the width is remembered")
        model.remember(width: 350, limit: 350)
        model.remember(width: 40, limit: 760)
        check(panel().width == 512, "a panel squeezed by a small window, or still opening, keeps the remembered width")
    }

    /// The real chat window, off screen. `keyboard`: it takes keys without Pippa coming to the front.
    @MainActor
    final class Stage {
        final class KeyWindow: NSWindow { override var isKeyWindow: Bool { true } }
        let window: NSWindow

        init(width: CGFloat = 1300, height: CGFloat = 700, keyboard: Bool = false) {
            window = (keyboard ? KeyWindow.self : NSWindow.self).init(contentRect: NSRect(x: -4000, y: -4000, width: width, height: height),
                              styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            ChatWindow.shared.staysClosed = true
            window.animationBehavior = .none
            // Without animations: with the display off macOS never finishes one, and the columns would stay where they were.
            window.contentView = NSHostingView(rootView: ChatView(chat: .shared, setup: .shared).transaction {
                $0.animation = nil
                $0.disablesAnimations = true
            })
            resize(width, height)
            window.orderFrontRegardless()
            if keyboard { NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window) }
        }

        func resize(_ width: CGFloat, _ height: CGFloat = 700) { window.setContentSize(NSSize(width: width, height: height)) }

        func close() { window.orderOut(nil); window.contentView = nil; Approvals.shared.dismiss("chat") }

        func views<V: NSView>(_ type: V.Type = V.self, in root: NSView? = nil) -> [V] {
            guard let root = root ?? window.contentView?.superview else { return [] }
            return ((root as? V).map { [$0] } ?? []) + root.subviews.flatMap { views(type, in: $0) }
        }

        /// The widths of the list and the panel (0 while hidden) and what is left for the conversation. The list floats
        /// over the conversation's view, so that view is always as wide as the window.
        var columns: (list: CGFloat, conversation: CGFloat, panel: CGFloat) {
            func width(_ split: NSSplitView?, _ index: Int) -> CGFloat {
                guard let split, index < split.arrangedSubviews.count else { return 0 }
                let view = split.arrangedSubviews[index]
                return view.isHidden || split.isSubviewCollapsed(view) ? 0 : view.frame.width.rounded()
            }
            let all = views(NSSplitView.self)
            let list = width(all.first, 0), panel = width(all.dropFirst().first, 1)
            return (list, (window.contentView?.frame.width ?? 0) - list - panel, panel)
        }

        /// Waits until this holds and goes on holding: how long a change takes depends on what else the Mac does.
        func holds(_ expected: () -> Bool) async -> Bool {
            var still = 0
            for _ in 0..<100 where still < 6 {
                try? await Task.sleep(for: .milliseconds(50))
                window.contentView?.layoutSubtreeIfNeeded()
                still = expected() ? still + 1 : 0
            }
            return still >= 6
        }

        /// The person's own drag of the panel's edge, to the left: the split view follows these events like real ones.
        func dragEdge(from width: CGFloat, by steps: [CGFloat]) {
            guard let split = views(NSSplitView.self).dropFirst().first else { return }
            let edge = split.convert(NSPoint(x: split.bounds.width - width, y: 300), to: nil)
            func mouse(_ type: NSEvent.EventType, _ dx: CGFloat) -> NSEvent? {
                NSEvent.mouseEvent(with: type, location: NSPoint(x: edge.x - dx, y: edge.y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            }
            for event in steps.map({ mouse(.leftMouseDragged, $0) }) + [mouse(.leftMouseUp, steps.last ?? 0)] {
                if let event { NSApp.postEvent(event, atStart: false) }
            }
            if let down = mouse(.leftMouseDown, 0) { split.mouseDown(with: down) }
        }

        /// What VoiceOver finds under this label, in the window's content and in its bar. SwiftUI's elements only answer
        /// to the names of the accessibility methods, not to the protocol.
        func element(_ label: String) -> (value: String, frame: NSRect)? { found(label).map { ($0.value, $0.frame) } }

        /// These words stand in the window, as a text of their own.
        func reads(_ words: String) -> Bool { found(words, by: "accessibilityValue") != nil }

        /// Presses the button with this label as VoiceOver does.
        @discardableResult
        func press(_ label: String) -> Bool { found(label)?.object.perform(NSSelectorFromString("accessibilityPerformPress")) != nil }

        func isEnabled(_ label: String) -> Bool { found(label)?.object.value(forKey: "accessibilityEnabled") as? Bool == true }

        private func found(_ label: String, by name: String = "accessibilityLabel") -> (object: NSObject, value: String, frame: NSRect)? {
            NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true as NSNumber, with: "AXEnhancedUserInterface")
            func get(_ object: NSObject, _ name: String) -> Any? { object.responds(to: NSSelectorFromString(name)) ? object.value(forKey: name) : nil }
            var seen: Set<ObjectIdentifier> = [], open: [NSObject] = [window.contentView?.superview].compactMap { $0 }
            while let object = open.popLast() {
                guard seen.insert(ObjectIdentifier(object)).inserted else { continue }
                if get(object, name) as? String == label, let frame = get(object, "accessibilityFrame") as? NSRect, !frame.isEmpty {
                    return (object, get(object, "accessibilityValue") as? String ?? "", frame)
                }
                open += (object as? NSView)?.subviews ?? []
                open += ((get(object, "accessibilityChildren") as? [Any]) ?? []).compactMap { $0 as? NSObject }
            }
            return nil
        }
    }

    private static func answer(_ text: String, sources: Int = 0) -> ChatMessage {
        var answer = ChatMessage(role: .assistant, text: text)
        answer.sources = (0..<sources).map { ChatSource(kind: .file, name: "File \($0).pdf", location: "/tmp/file-\($0).pdf", detail: "Page 1") }
        return answer
    }

    /// Two conversations, the first one on screen.
    private static func sample() -> ChatModel {
        Snapshots.reset()
        ChatModel.shared.showSample(["panel", "other"].map { id in
            Conversation(id: id, title: id, updated: Date(), messages: [ChatMessage(role: .user, text: "Question"), answer("Answer", sources: id == "panel" ? 3 : 0)])
        }, current: "panel", answering: false)
        return .shared
    }

    /// Opening, dragging and closing the panel, in a wide and in a narrow window.
    private static func window(_ check: (Bool, String) -> Void) async {
        _ = sample()
        let panel = SidePanelModel.shared, stage = Stage()
        defer { stage.close(); Snapshots.reset() }
        func reach(_ name: String, _ expected: ((list: CGFloat, conversation: CGFloat, panel: CGFloat)) -> Bool) async {
            let ok = await stage.holds { expected(stage.columns) }
            check(ok, ok ? name : "\(name) – \(stage.columns), window \(stage.window.frame.width)")
        }
        let list = Layout.sidebarIdeal
        await reach("the panel stays closed at first") { $0 == (list, 1300 - list, 0) }
        panel.show(.details)
        await reach("it opens beside the list and the conversation") { $0 == (list, 1300 - list - SidePanelModel.idealWidth, SidePanelModel.idealWidth) }
        stage.dragEdge(from: SidePanelModel.idealWidth, by: [60, 120])
        let wide = SidePanelModel.idealWidth + 120
        await reach("dragging the edge makes it wider") { $0.panel == wide && panel.width == wide }
        panel.show(.browser)
        await reach("the next tab keeps the width") { $0.panel == wide }
        panel.close()
        await reach("closing gives the room back") { $0 == (list, 1300 - list, 0) }
        panel.show(.details)
        await reach("it opens again as wide as it was") { $0.panel == wide }
        for width: CGFloat in [1000, 640] {
            let expected = PanelRoom.covers(window: width, list: PanelRoom.list) ? width : min(wide, PanelRoom.limit(window: width, list: PanelRoom.list))
            stage.resize(width)
            await reach("in a window of \(Int(width)) pt the list makes room") { $0 == (0, width - expected, expected) }
            panel.close()
            await reach("the list is back when the panel closes") { $0 == (list, width - list, 0) }
            panel.show(.browser)
            await reach("a page that opens there makes the list leave, and the window stays as it is") {
                $0 == (0, width - expected, expected) && stage.window.frame.width == width
            }
        }
        stage.resize(1300)
        await reach("with room again, everything is as before") { $0 == (list, 1300 - list - wide, wide) && panel.width == wide }
        // A chart opened large takes what it can get, and no more.
        ArtifactRegistry.shared.register(PanelArtifact(id: "x", title: "X", symbol: "chart.bar", conversation: "panel"))
        panel.show(.artifact("x"), enlarged: true)
        for width: CGFloat in [1300, 1100, 1000, 740] {
            stage.resize(width)
            await reach("beside a large chart the conversation is at least 420 pt wide in a window of \(Int(width)) pt") {
                $0.panel >= SidePanelModel.minWidth && $0.panel == PanelRoom.limit(window: width, list: PanelRoom.list) && $0.conversation >= 420 && stage.window.frame.width == width
            }
        }
    }

    /// The list dragged as wide as it goes, before the panel opens and beside the open panel.
    private static func wideList(_ check: (Bool, String) -> Void) async {
        _ = sample()
        let panel = SidePanelModel.shared, stage = Stage()
        defer { stage.close(); Snapshots.reset() }
        _ = await stage.holds { stage.columns.list == PanelRoom.list }
        ArtifactRegistry.shared.register(PanelArtifact(id: "x", title: "X", symbol: "chart.bar", conversation: "panel"))
        for window: CGFloat in [1300, 1100] {
            for opensFirst in [false, true] {
                stage.resize(window)
                if opensFirst { panel.show(.artifact("x"), enlarged: true); _ = await stage.holds { stage.columns.panel > 0 } }
                stage.views(NSSplitView.self).first?.setPosition(340, ofDividerAt: 0)
                _ = await stage.holds { stage.columns.list == 340 }
                if !opensFirst { panel.show(.artifact("x"), enlarged: true) }
                let ok = await stage.holds { stage.columns.list > 300 && stage.columns.conversation >= PanelRoom.minConversation && stage.columns.panel >= PanelRoom.minPanel }
                check(ok, "beside a list of 340 pt the conversation keeps its 420 pt in a window of \(Int(window)) pt, \(opensFirst ? "also when the list is dragged later" : "and the panel gets the rest") \(stage.columns)")
                panel.close()
                stage.views(NSSplitView.self).first?.setPosition(PanelRoom.list, ofDividerAt: 0)
                _ = await stage.holds { stage.columns.list == PanelRoom.list && stage.columns.panel == 0 }
            }
        }
    }

    /// Changing conversations: the panel, the browser and the artifacts go with them.
    private static func conversations(_ check: (Bool, String) -> Void) async {
        let chat = sample(), panel = SidePanelModel.shared, artifacts = ArtifactRegistry.shared, stage = Stage()
        defer { stage.close(); Snapshots.reset() }
        panel.show(.details)
        _ = await stage.holds { stage.columns.panel > 0 }
        chat.newConversation()
        let hidden = await stage.holds { stage.columns.panel == 0 }
        chat.select("panel")
        let back = await stage.holds { stage.columns.panel == panel.width }
        check(hidden && back, "Details hides on a new conversation and is there again back in the first one")
        artifacts.register(PanelArtifact(id: "x", title: "X", symbol: "chart.bar", conversation: "panel"))
        panel.show(.artifact("x"))
        chat.select("other")
        let gone = await stage.holds { stage.columns.panel == 0 }
        chat.select("panel")
        let again = await stage.holds { stage.columns.panel == panel.width && panel.tab == .artifact }
        check(gone && again, "a result hides beside a conversation without one and is there again back in its own")

        chat.select("other")
        let followed = await stage.holds { panel.browser.displayedKey == "other" }
        chat.select("panel")
        let followedBack = await stage.holds { panel.browser.displayedKey == "panel" }
        check(followed && followedBack, "the browser follows the conversation on screen")

        artifacts.register(PanelArtifact(id: "y", title: "Y", symbol: "chart.bar", conversation: "other"))
        chat.delete("other")
        check(artifacts.items.map(\.id) == ["x"], "deleting a conversation drops its results, and only its own")
    }

    /// What the Result tab shows: `now` follows every update, `first` is state the view was made with.
    private struct Probe: NSViewRepresentable {
        var now: String
        final class Box: NSView { var first = "", now = "" }
        func makeNSView(context: Context) -> Box { let box = Box(); box.first = now; return box }
        func updateNSView(_ box: Box, context: Context) { box.now = now }
    }

    private static func artifacts(_ check: (Bool, String) -> Void) async {
        let chat = sample(), panel = SidePanelModel.shared, artifacts = ArtifactRegistry.shared, stage = Stage()
        defer { stage.close(); ChatView.redrawnForCheck = nil; Snapshots.reset() }
        func register(_ id: String, _ text: String, in conversation: String) {
            artifacts.register(PanelArtifact(id: id, title: id, symbol: "chart.bar", conversation: conversation) { AnyView(Probe(now: text)) })
        }
        func shows(_ now: String, madeAs first: String) async -> Bool {
            await stage.holds { stage.views(Probe.Box.self).map { [$0.now, $0.first] } == [[now, first]] }
        }
        register("x", "x1", in: "panel")
        panel.show(.artifact("x"))
        let shown = await shows("x1", madeAs: "x1")
        register("x", "x2", in: "panel")
        let updated = await shows("x2", madeAs: "x1")
        check(shown && updated, "a result registered again shows its new content and keeps its view")
        register("y", "y1", in: "panel")
        panel.show(.artifact("y"))
        check(await shows("y1", madeAs: "y1"), "the next result starts with a view of its own")
        register("z", "z1", in: "other")
        chat.select("other")
        check(await shows("z1", madeAs: "z1"), "so does the result of another conversation")

        var redraws = 0
        ChatView.redrawnForCheck = { redraws += 1 }
        for step in 1...5 {
            register("y", "y\(step + 1)", in: "panel")
            register("v", "v\(step)", in: "never shown")
            _ = await stage.holds { true }
        }
        // SwiftUI still answers once to the conversation it drew before this one.
        check(redraws <= 1, "results of other conversations do not redraw the window (\(redraws) of 5)")
        artifacts.remove("z")
        let left = await stage.holds { stage.columns.panel == 0 }
        check(left && redraws > 0, "removing the last result on screen does")
    }

    /// The toolbar button: how much Pippa read or changed, unless Details says it already.
    private static func button(_ check: (Bool, String) -> Void) async {
        let chat = sample(), panel = SidePanelModel.shared, stage = Stage()
        defer { stage.close(); Snapshots.reset() }
        func counts(_ expected: String) async -> Bool {
            await stage.holds { stage.element(T("Show or hide the panel", table: "App"))?.value == expected }
        }
        let three = T("%lld read or changed", table: "App", 3)
        check(await counts(three), "the button counts what Pippa read or changed")
        panel.show(.browser)
        check(await counts(three), "also beside the browser")
        panel.show(.details)
        check(await counts(""), "but not while Details shows it")
        panel.close()
        chat.select("other")
        check(await counts(""), "nothing read or changed, nothing counted")
    }

    /// The composer stays whole in the smallest window with room for both, whatever the panel shows.
    private static func shortWindows(_ check: (Bool, String) -> Void) async {
        let chat = sample(), panel = SidePanelModel.shared, stage = Stage(width: 740, height: 460)
        defer { stage.close(); Snapshots.reset() }
        var long = answer("Answer", sources: 6)
        long.destination = "An online AI with a name that needs more than one line beside a conversation"
        long.checkedDates = ["1 November 2026"]; long.unsupportedDates = ["19 November 2026"]
        chat.showSample([Conversation(id: "panel", title: "Panel", updated: Date(), messages: [ChatMessage(role: .user, text: "Question"), long])],
                        current: "panel", answering: false)
        ArtifactRegistry.shared.register(PanelArtifact(id: "x", title: "X", symbol: "chart.bar", conversation: "panel"))
        /// The composer's lowest control, from the window's lower edge.
        func room() -> CGFloat? {
            guard let send = stage.element(T("Send", table: "App")), send.frame.maxX <= stage.window.frame.maxX - 8 else { return nil }
            return (send.frame.minY - stage.window.frame.minY).rounded()
        }
        _ = await stage.holds { room() != nil }
        let expected = room()
        check((expected ?? 0) > 0, "the composer is whole there (\(expected ?? -1))")
        for (name, content) in [("Details", SidePanelContent.details), ("a result", .artifact("x")), ("the browser", .browser)] {
            for height: CGFloat in [460, 560, 640] {
                panel.show(content)
                stage.resize(740, height)
                let ok = await stage.holds { stage.columns.panel == 320 && expected != nil && room() == expected }
                check(ok, "it stays whole beside \(name) at \(Int(height)) pt" + (ok ? "" : " – \(room() ?? -1) instead of \(expected ?? -1)"))
            }
        }
        WKBrowserSession.shared.showHandoff("Please sign in here. Pippa never sees your password. Then choose Done.", conversation: "panel")
        stage.resize(740, 460)
        check(await stage.holds { room() == expected }, "and beside a page that waits for the person")
        stage.resize(640, 460)
        _ = await stage.holds { stage.columns.panel == 640 }
        panel.close()
        check(await stage.holds { stage.columns.panel == 0 && stage.columns.list > 0 && room() == expected }, "and is there again, whole beside the list, when a panel that covered it closes")
    }

    /// A question comes while the panel covers the conversation, or while the conversation is scrolled away from it.
    private static func questions(_ check: (Bool, String) -> Void) async {
        let chat = sample(), panel = SidePanelModel.shared, approvals = Approvals.shared, stage = Stage(width: 640, keyboard: true)
        defer { approvals.cancelAll(); stage.close(); chat.showSample([], current: nil, answering: false); Snapshots.reset() }
        let yes = "Search Now", no = "Not Now"
        func ask(_ id: String) { Task { await approvals.ask(PiUIRequest(id: id, method: "confirm", title: "Search the web?", message: "For: rent", options: [no, yes])) } }
        func escape() {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: stage.window.windowNumber,
                                               context: nil, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53) else { return }
            if !stage.window.performKeyEquivalent(with: event) { stage.window.sendEvent(event) }
        }
        /// The card's buttons are inside the window, above the composer.
        func sees() -> Bool {
            guard let frame = stage.element(yes)?.frame, let send = stage.element(T("Stop", table: "App"))?.frame ?? stage.element(T("Send", table: "App"))?.frame else { return false }
            return stage.window.frame.contains(frame) && frame.minY > send.maxY
        }
        func open() -> [String] { approvals.questions.map(\.id) }

        var conversations = chat.conversations
        conversations[0].messages[1].text = (1...60).map { "Line \($0)" }.joined(separator: "\n\n")
        for content in [SidePanelContent.browser, .details] {
            chat.showSample(conversations, current: "panel", answering: true)
            panel.show(content)
            _ = await stage.holds { stage.columns.panel == 640 }
            escape()
            ask("covered")
            // The card is there, and the window has only begun to change.
            for _ in 0..<40 where open().isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
            try? await Task.sleep(for: .milliseconds(200))
            escape()
            check(open() == ["covered"], "Escape meant for the panel (\(content)) is no answer to the question that came a moment ago")
            check(await stage.holds { stage.columns.panel == 0 && stage.columns.list == 0 && sees() }, "a question uncovers the conversation in a small window (\(content)): \(stage.columns)")
            let button = T("Show or hide the panel", table: "App"), isOff = !stage.isEnabled(button)
            try? await Task.sleep(for: .seconds(1.2))
            escape()
            check(await stage.holds { open().isEmpty }, "then Escape says no to it")
            check(await stage.holds { stage.columns.panel == 640 && panel.isOpen && stage.isEnabled(button) } && isOff, "and the panel is back, and with it its button: \(stage.columns) \(isOff)")
            approvals.cancelAll()
        }
        panel.close()
        stage.resize(1300)
        chat.showSample(conversations, current: "panel", answering: true)
        _ = await stage.holds { stage.columns.list > 0 }
        ask("scrolled")
        _ = await stage.holds { sees() }
        try? await Task.sleep(for: .seconds(1.2))
        // A little further up than the window is high.
        for scroll in stage.views(NSScrollView.self) where scroll.contentView.bounds.width > 420 && (scroll.documentView?.frame.height ?? 0) > 1500 {
            let top = scroll.contentView.bounds.minY - stage.window.frame.height * 0.7
            scroll.contentView.scroll(to: NSPoint(x: 0, y: top)); scroll.reflectScrolledClipView(scroll.contentView)
        }
        let isAway = await stage.holds { !sees() }
        escape()
        check(await stage.holds { isAway && open() == ["scrolled"] }, "Escape is no answer to a question scrolled out of sight (\(isAway), \(open()))")
    }

    /// The width the person drags the panel to.
    private static func widths(_ check: (Bool, String) -> Void) async {
        _ = sample()
        let panel = SidePanelModel.shared, stage = Stage(width: 1500)
        defer { stage.close(); Snapshots.reset() }
        panel.show(.details)
        _ = await stage.holds { stage.columns.panel == 400 }
        stage.dragEdge(from: 400, by: [60, 120])
        _ = await stage.holds { stage.columns.panel == 520 }
        stage.resize(1600)
        var ok = await stage.holds { stage.columns.panel == 520 }
        check(ok, "a dragged width holds when the window grows (\(stage.columns.panel))")
        stage.resize(1300)
        ok = await stage.holds { stage.columns.panel == 520 }
        check(ok, "and when it shrinks with room for it (\(stage.columns.panel))")
        // Far past the limit: neither during the drag nor afterwards does the conversation lose its room.
        var widest: CGFloat = 0
        let split = stage.views(NSSplitView.self).dropFirst().first
        let watch = NotificationCenter.default.addObserver(forName: NSSplitView.didResizeSubviewsNotification, object: split, queue: nil) { _ in
            MainActor.assumeIsolated { widest = max(widest, stage.columns.panel) }
        }
        defer { NotificationCenter.default.removeObserver(watch) }
        let limit = PanelRoom.limit(window: 1300, list: PanelRoom.list)
        for _ in 0..<2 where ok {
            stage.dragEdge(from: 520, by: [100, 300, 600])
            ok = await stage.holds { stage.columns.panel == limit && panel.width == limit }
            stage.dragEdge(from: limit, by: [520 - limit])
            let back = await stage.holds { stage.columns.panel == 520 && panel.width == 520 }
            ok = ok && back
        }
        check(ok && widest <= limit, "dragging stops where the conversation needs its room (\(stage.columns), at most \(widest) of \(limit))")
        stage.resize(1000)
        _ = await stage.holds { stage.columns.panel == 520 }
        stage.dragEdge(from: 520, by: [100, 400])
        let narrow = PanelRoom.limit(window: 1000, list: PanelRoom.list)
        ok = await stage.holds { stage.columns == (0, 1000 - narrow, narrow) }
        check(ok, "in a narrow window too (\(stage.columns))")
        stage.dragEdge(from: narrow, by: [-100, -400, -narrow + 1])
        ok = await stage.holds { stage.columns.panel == 0 && !panel.isOpen && panel.width == narrow }
        check(ok, "dragging the panel shut closes it and keeps its width (\(stage.columns), \(panel.width))")
    }

    /// A receipt with something to press is a card; one that only says what happened is a line of text.
    private static func receipts(_ check: (Bool, String) -> Void) {
        func receipt(_ outcome: String, undo: String? = nil) -> PippaMCPWriteReceipt {
            var receipt = PippaMCPWriteReceipt(action: "calendarAdd", outcome: outcome, name: "Dentist, 9:00")
            receipt.undo = undo
            return receipt
        }
        /// Where the first ink starts, and whether there is a surface at the right end.
        func drawn<V: View>(_ row: V) -> (left: Int, card: Bool)? {
            let renderer = ImageRenderer(content: row.frame(width: Layout.column))
            renderer.scale = 1
            guard let image = renderer.cgImage else { return nil }
            let bitmap = NSBitmapImageRep(cgImage: image), middle = bitmap.pixelsHigh / 2
            func ink(_ x: Int, _ y: Int) -> Bool { (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.3 }
            let left = (0..<bitmap.pixelsWide).first { x in (0..<bitmap.pixelsHigh).contains { ink(x, $0) } }
            return (left ?? -1, ink(bitmap.pixelsWide - 30, middle))
        }
        let undone = RunSummary(run: UUID(), changes: 2, undone: 2), saved = RunSummary(run: UUID(), changes: 2, checked: 2, undoable: 2)
        let lines = [drawn(ReceiptRow(receipt: receipt("done", undo: "removed"))), drawn(ReceiptRow(receipt: receipt("failed"))), drawn(RunReceiptRow(summary: undone, undo: {}))]
        check(lines.allSatisfy { $0?.card == false && (0...3).contains($0?.left ?? -1) },
              "a receipt without buttons is a line on the column's left edge (\(lines.map { $0.map { "\($0.left) \($0.card)" } ?? "-" }))")
        check(drawn(ReceiptRow(receipt: receipt("done")))?.card == true && drawn(RunReceiptRow(summary: saved, undo: {}))?.card == true, "a receipt with buttons is a card")
    }
}
