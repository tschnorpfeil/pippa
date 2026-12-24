import AppKit
import PippaCore
import SwiftUI

/// Also run by `Pippa --check-approvals`: the side panel opens on the right tab, gives it back, remembers its width and
/// makes room in a small window. The window stays off screen and nothing is written to the person's settings.
@MainActor
enum SidePanelChecks {
    static func run() async -> Int32 {
        var failures: Int32 = 0
        func check(_ ok: Bool, _ name: String) {
            print("\(ok ? "PASS" : "FAIL") side panel: \(name)")
            if !ok { failures += 1 }
        }
        choices(check)
        await window(check)
        return failures == 0 ? 0 : 1
    }

    private static func choices(_ check: (Bool, String) -> Void) {
        let suite = "app.pippa.side-panel-checks"
        guard let defaults = UserDefaults(suiteName: suite) else { return check(false, "separate settings for the checks") }
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.removePersistentDomain(forName: suite)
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
        check(!model.isOpen && !browser.isOpen && !defaults.bool(forKey: "contextPanel"), "closing closes the browser too and is remembered")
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
        check(SidePanelModel.limit(window: 640) == 320 && SidePanelModel.limit(window: 1240) == 672 && SidePanelModel.limit(window: 2000) == 760,
              "the conversation keeps its room in every window")
    }

    /// The real chat window, off screen.
    private static func window(_ check: (Bool, String) -> Void) async {
        Snapshots.reset()
        defer { Snapshots.reset() }
        let chat = ChatModel.shared, panel = SidePanelModel.shared
        chat.showSample([Conversation(id: "panel", title: "Panel", updated: Date(), messages: [
            ChatMessage(role: .user, text: "Question"), ChatMessage(role: .assistant, text: "Answer"),
        ])], current: "panel", answering: false)
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 1300, height: 700),
                              styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        // Without animations: with the display off macOS never finishes one, and the columns would stay where they were.
        let host = NSHostingView(rootView: ChatView(chat: chat, setup: .shared).transaction {
            $0.animation = nil
            $0.disablesAnimations = true
        })
        window.contentView = host
        window.setContentSize(NSSize(width: 1300, height: 700))
        window.orderFrontRegardless()
        defer { window.orderOut(nil); window.contentView = nil; Approvals.shared.dismiss("chat") }
        func splits(_ view: NSView?) -> [NSSplitView] {
            guard let view else { return [] }
            return ((view as? NSSplitView).map { [$0] } ?? []) + view.subviews.flatMap(splits)
        }
        /// The widths of the list and the panel (0 while hidden) and what is left for the conversation. The list floats
        /// over the conversation's view, so that view is always as wide as the window.
        func columns() -> (list: CGFloat, conversation: CGFloat, panel: CGFloat) {
            func width(_ split: NSSplitView?, _ index: Int) -> CGFloat {
                guard let split, index < split.arrangedSubviews.count else { return 0 }
                let view = split.arrangedSubviews[index]
                return view.isHidden || split.isSubviewCollapsed(view) ? 0 : view.frame.width.rounded()
            }
            let all = splits(window.contentView)
            let list = width(all.first, 0), panel = width(all.dropFirst().first, 1)
            return (list, (window.contentView?.frame.width ?? 0) - list - panel, panel)
        }
        /// Waits until the columns stand still as expected: how long the slide takes depends on what else the Mac does.
        func reach(_ name: String, _ expected: ((list: CGFloat, conversation: CGFloat, panel: CGFloat)) -> Bool) async {
            var still = 0
            for _ in 0..<100 where still < 6 {
                try? await Task.sleep(for: .milliseconds(50))
                window.contentView?.layoutSubtreeIfNeeded()
                still = expected(columns()) ? still + 1 : 0
            }
            check(still >= 6, still >= 6 ? name : "\(name) – \(columns()), window \(window.frame.width)")
        }
        let list = Layout.sidebarIdeal
        await reach("the panel stays closed at first") { $0 == (list, 1300 - list, 0) }
        panel.show(.details)
        await reach("it opens beside the list and the conversation") { $0 == (list, 1300 - list - SidePanelModel.idealWidth, SidePanelModel.idealWidth) }
        // The person's own drag, 120 points to the left: the split view follows these events like real ones.
        if let split = splits(window.contentView).dropFirst().first {
            let edge = split.convert(NSPoint(x: 1300 - SidePanelModel.idealWidth, y: 300), to: nil)
            func mouse(_ type: NSEvent.EventType, _ dx: CGFloat) -> NSEvent? {
                NSEvent.mouseEvent(with: type, location: NSPoint(x: edge.x - dx, y: edge.y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            }
            for event in [mouse(.leftMouseDragged, 60), mouse(.leftMouseDragged, 120), mouse(.leftMouseUp, 120)].compactMap({ $0 }) {
                NSApp.postEvent(event, atStart: false)
            }
            if let down = mouse(.leftMouseDown, 0) { split.mouseDown(with: down) }
        }
        let wide = SidePanelModel.idealWidth + 120
        await reach("dragging the edge makes it wider") { $0.panel == wide && panel.width == wide }
        panel.show(.browser)
        await reach("the next tab keeps the width") { $0.panel == wide }
        panel.close()
        await reach("closing gives the room back") { $0 == (list, 1300 - list, 0) }
        panel.show(.details)
        await reach("it opens again as wide as it was") { $0.panel == wide }
        for width: CGFloat in [1000, 640] {
            let expected = min(wide, SidePanelModel.limit(window: width))
            window.setContentSize(NSSize(width: width, height: 700))
            await reach("in a window of \(Int(width)) pt the list makes room") { $0 == (0, width - expected, expected) }
            panel.close()
            await reach("the list is back when the panel closes") { $0 == (list, width - list, 0) }
            panel.show(.browser)
            await reach("a page that opens there makes the list leave, and the window stays as it is") {
                $0 == (0, width - expected, expected) && window.frame.width == width
            }
        }
        window.setContentSize(NSSize(width: 1300, height: 700))
        await reach("with room again, everything is as before") { $0 == (list, 1300 - list - wide, wide) && panel.width == wide }
    }
}
