import AppKit
import PippaCore
import SwiftUI

/// Also run by `Pippa --check-approvals`: what VoiceOver finds on every main screen, read from the snapshot scenes in
/// windows off screen. Everything a person can act on has a name that says what it does, two neighbours never share one,
/// and no drawing is read out as the name of its symbol. `PIPPA_ACCESSIBILITY_DUMP=1` prints every element.
@MainActor
enum AccessibilityChecks {
    /// The chat window in these states, the settings pages and the sheets that are scenes of their own.
    private static let scenes = [
        // Conversation with cards, a running answer, question cards.
        "conversation", "cards", "cards-photos", "web-sources-open", "files-diff", "files-saved", "files-search", "mail-draft-card", "mail-send-card",
        "run-receipt-open", "artifacts-charts", "artifacts-checklist", "artifacts-draft", "artifacts-table", "next-steps", "selection", "edit", "error",
        "answering", "work-steps", "approval", "approval-command", "ask-select", "password", "attachments", "sent-along", "along",
        // Details, browser and artifact panels.
        "details-facts", "details-online", "context", "panel-artifact", "artifacts-panel-table", "artifacts-panel-draft", "panel-browser", "panel-handoff",
        "browser-empty", "browser-page", "browser-click", "browser-paused", "browser-file", "browser-offline",
        // Command-K, "@", "/" and the list.
        "palette-recent", "palette-results", "mention-typed", "slash", "sidebar-several", "sidebar-undo", "sidebar-search",
        // Settings and sheets.
        "settings-window", "settings-general", "settings-ai", "settings-permissions", "settings-forYou", "settings-forYou-on", "settings-vault",
        "settings-updates", "settings-ai-mac", "settings-ai-local-server", "local-server-sheet", "providers", "provider-login",
        "share-review", "vault-offer",
        // Start page and For You.
        "welcome", "setup", "today-full", "today-offer", "today-settings", "for-you-paused-routines", "routine-editor",
    ]

    struct Element {
        let role: String, subrole: String, name: String, value: String, help: String, frame: NSRect
    }

    private static let actionable: Set<String> = [
        "AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXLink", "AXTextField", "AXTextArea",
        "AXSlider", "AXDisclosureTriangle", "AXComboBox",
    ]

    static func run() async -> Int32 {
        var failures: Int32 = 0
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pippa-accessibility-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        Snapshots.makeFixtures(in: folder)
        let glass = Theme.drawsGlass, inference = SettingsModel.shared.inferenceSettings
        Theme.drawsGlass = false
        defer { Theme.drawsGlass = glass; SettingsModel.shared.showForSnapshot(inference); Snapshots.reset() }

        func report(_ screen: String, _ found: [Element]) {
            if ProcessInfo.processInfo.environment["PIPPA_ACCESSIBILITY_DUMP"] == "1" {
                for element in found { print("     \(screen): \(element.role) \(element.subrole) “\(element.name)” value “\(element.value.prefix(60))” help “\(element.help.prefix(60))” \(element.frame.integral)") }
            }
            let problems = problems(in: found)
            print("\(problems.isEmpty && !found.isEmpty ? "PASS" : "FAIL") accessibility: \(screen) (\(found.count) elements)")
            for problem in problems { print("     \(problem)") }
            if !problems.isEmpty || found.isEmpty { failures += 1 }
        }

        let all = Dictionary(Snapshots.areas.flatMap { $0.scenes() }.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        let only = ProcessInfo.processInfo.environment["PIPPA_ACCESSIBILITY_ONLY"]?.split(separator: ",").map(String.init)
        for name in scenes where only?.contains(name) ?? true {
            guard let scene = all[name] else { print("FAIL accessibility: no scene \(name)"); failures += 1; continue }
            Snapshots.reset()
            scene.prepare()
            if let panel = scene.panel { SidePanelModel.shared.showForSnapshot(panel) }
            await scene.settle?()
            // Tall enough that lazy lists build their rows.
            let size = NSSize(width: scene.size.width, height: max(scene.size.height, scene.chrome ? 900 : 1400))
            report(name, await read(scene.view(), size))
        }
        for (name, prepare) in islandScenes() where only?.contains(name) ?? true {
            Snapshots.reset()
            await prepare()
            let view = IslandPanelView(island: .shared, chat: .shared, setup: .shared, approvals: .shared, edge: IslandEdge())
                .background(Color.black)
            report(name, await read(view, NSSize(width: 440, height: 700)))
        }
        Approvals.shared.cancelAll()
        func check(_ ok: Bool, _ name: String) {
            print("\(ok ? "PASS" : "FAIL") accessibility: \(name)")
            if !ok { failures += 1 }
        }
        contrast(check)
        await announcements(check)
        print(failures == 0 ? "accessibility: all screens passed" : "accessibility: \(failures) screens failed")
        return failures == 0 ? 0 : 1
    }

    /// Text on the window's surfaces, light and dark: at least 4.5:1, and more while “Increase contrast” is on.
    private static func contrast(_ check: (Bool, String) -> Void) {
        func parts(_ color: NSColor) -> (rgb: [CGFloat], alpha: CGFloat) {
            let c = color.usingColorSpace(.sRGB) ?? color
            return ([c.redComponent, c.greenComponent, c.blueComponent], c.alphaComponent)
        }
        func over(_ top: (rgb: [CGFloat], alpha: CGFloat), _ ground: [CGFloat]) -> [CGFloat] { zip(top.rgb, ground).map { top.alpha * $0 + (1 - top.alpha) * $1 } }
        func light(_ rgb: [CGFloat]) -> CGFloat {
            let l = rgb.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
            return 0.2126 * l[0] + 0.7152 * l[1] + 0.0722 * l[2]
        }
        /// The worst ratio of this colour on any surface.
        func worst(_ color: Color, _ appearance: NSAppearance.Name) -> CGFloat {
            var result: CGFloat = 21
            NSAppearance(named: appearance)?.performAsCurrentDrawingAppearance {
                for surface in [NSColor(Theme.chatCard), Theme.chatTint, NSColor(Theme.chatInset), NSColor(Theme.chatUser)] {
                    let ground = parts(surface).rgb
                    for well in [ground, over(parts(NSColor(Theme.fill2)), ground)] {
                        let a = light(over(parts(NSColor(color)), well)), b = light(well)
                        result = min(result, (max(a, b) + 0.05) / (min(a, b) + 0.05))
                    }
                }
            }
            return result
        }
        let texts = [("ink", Theme.ink), ("ink2", Theme.ink2), ("ink3", Theme.ink3), ("accent", Theme.accent), ("ok", Theme.ok), ("need", Theme.need), ("bad", Theme.bad)]
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let low = texts.filter { worst($0.1, appearance) < 4.5 }.map(\.0)
            check(low.isEmpty, "every text colour has 4.5:1 in \(appearance.rawValue) \(low)")
        }
        for (normal, high) in [(NSAppearance.Name.aqua, NSAppearance.Name.accessibilityHighContrastAqua), (.darkAqua, .accessibilityHighContrastDarkAqua)] {
            for (name, shades) in [("secondary text", Theme.secondary), ("hints", Theme.hints)] {
                let before = worst(Color(nsColor: shades.pick(normal)), normal), after = worst(Color(nsColor: shades.pick(high)), normal)
                check(after >= 7 && after > before, "\(name) is stronger with Increase contrast in \(normal.rawValue) (\(String(format: "%.1f to %.1f", before, after)):1)")
            }
        }
    }

    /// What happens without the focus moving there is said aloud.
    private static func announcements(_ check: (Bool, String) -> Void) async {
        var said: [String] = []
        Spoken.heard = { said.append($0) }
        defer { Spoken.heard = nil; Snapshots.reset() }
        Snapshots.reset()
        let chat = ChatModel.shared
        chat.showSample(Snapshots.sampleConversations(answering: true), current: "c1", answering: true)
        Snapshots.askSampleQuestion()
        for _ in 0..<50 where said.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
        check(said.first?.hasPrefix(T("Pippa has a question", table: "Island")) == true, "a waiting question is announced")
        Approvals.shared.cancelAll()
        said = []
        chat.showEndForCheck()
        check(said == [T("Pippa has answered", table: "Answers")], "a finished answer is announced \(said)")
        // An edited or refused question whose failed answer is gone again: the answer before it says nothing about it.
        said = []
        chat.showSample(Snapshots.sampleConversations(), current: "c1", answering: true)
        chat.showEndForCheck(failed: true)
        check(said == [T("Pippa couldn’t answer", table: "Answers")], "a failed answer that is gone again is announced as failed \(said)")
    }

    /// The open island: at rest, at work, with an answer and with a question.
    private static func islandScenes() -> [(String, @MainActor () async -> Void)] {
        let chat = ChatModel.shared
        func show(_ flash: ChatModel.Unseen? = nil) {
            Island.shared.showForSnapshot(IslandStatus.current(chat: chat, setup: .shared, questions: Approvals.shared.questions.count, flash: flash, targeted: false),
                                          fresh: flash == nil ? nil : chat.conversations.first?.messages.last?.id)
        }
        return [
            ("island-empty", { show() }),
            ("island-working", { chat.showSample(Snapshots.sampleConversations(answering: true), current: "c1", answering: true); show() }),
            ("island-answer", { chat.showSample(Snapshots.sampleConversations(), current: "c1", answering: false); show(.answer) }),
            ("island-question", {
                chat.showSample(Snapshots.sampleConversations(answering: true), current: "c1", answering: true)
                Snapshots.askSampleQuestion()
                for _ in 0..<50 where Approvals.shared.questions.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
                show()
            }),
        ]
    }

    private static func read<V: View>(_ view: V, _ size: NSSize) async -> [Element] {
        let window = TodayPageChecks.window(view, size)
        defer { window.orderOut(nil); window.contentView = nil; Approvals.shared.dismiss("chat") }
        var found: [Element] = [], still = 0
        for _ in 0..<80 where still < 5 {
            try? await Task.sleep(for: .milliseconds(50))
            window.contentView?.layoutSubtreeIfNeeded()
            let next = elements(in: window)
            still = next.count == found.count ? still + 1 : 0
            found = next
        }
        return found
    }

    /// The window's content and its bar, without the window's own three buttons and the parts of scroll bars.
    static func elements(in window: NSWindow) -> [Element] {
        NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true as NSNumber, with: "AXEnhancedUserInterface")
        func get(_ object: NSObject, _ name: String) -> Any? { object.responds(to: NSSelectorFromString(name)) ? object.value(forKey: name) : nil }
        func text(_ object: NSObject, _ name: String) -> String {
            let value = get(object, name)
            return ((value as? String) ?? (value as? NSAttributedString)?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var seen: Set<ObjectIdentifier> = [], open: [NSObject] = [window], found: [Element] = []
        while let object = open.popLast() {
            guard seen.insert(ObjectIdentifier(object)).inserted, get(object, "accessibilityHidden") as? Bool != true else { continue }
            let role = text(object, "accessibilityRole")
            if role == "AXScrollBar" { continue }
            // The list at the side is only found through its views.
            open += (object as? NSView)?.subviews ?? []
            open += ((get(object, "accessibilityChildren") as? [Any]) ?? []).compactMap { $0 as? NSObject }
            // The window's field editor types for the field that has the keyboard; other text that can't be typed in is read.
            if let view = object as? NSTextView, view.isFieldEditor { continue }
            let typed = (object as? NSTextView)?.isEditable ?? true
            let ignored = object.responds(to: NSSelectorFromString("isAccessibilityElement")) && (object.value(forKey: "accessibilityElement") as? Bool) == false
            let subrole = text(object, "accessibilitySubrole")
            if ignored || ["AXCloseButton", "AXMinimizeButton", "AXZoomButton", "AXFullScreenButton", "AXToolbarButton"].contains(subrole) { continue }
            let kind = role == "AXTextArea" && !typed ? "AXStaticText" : role
            guard actionable.contains(kind) || kind == "AXImage" || kind == "AXStaticText",
                  let frame = get(object, "accessibilityFrame") as? NSRect, !frame.isEmpty else { continue }
            let value = text(object, "accessibilityValue")
            var name = text(object, "accessibilityLabel")
            if name.isEmpty { name = text(object, "accessibilityTitle") }
            if name.isEmpty, let title = get(object, "accessibilityTitleUIElement") as? NSObject {
                name = text(title, "accessibilityValue")
                if name.isEmpty { name = text(title, "accessibilityTitle") }
            }
            if name.isEmpty, role == "AXTextField" || role == "AXTextArea" { name = text(object, "accessibilityPlaceholderValue") }
            if name.isEmpty, kind == "AXStaticText" { name = value }
            found.append(Element(role: kind, subrole: subrole, name: name, value: value, help: text(object, "accessibilityHelp"), frame: window.convertFromScreen(frame)))
        }
        // The view a named switch is drawn with says nothing of its own; VoiceOver stops at the switch.
        return found.filter { element in
            !element.name.isEmpty || !found.contains { !$0.name.isEmpty && actionable.contains($0.role) && $0.frame.contains(NSPoint(x: element.frame.midX, y: element.frame.midY)) }
        }
    }

    /// What macOS calls the symbols drawn in controls, in the language of this run (“Up and down chevrons”).
    private static let controlSymbols: Set<String> = Set([
        "xmark", "ellipsis", "plus", "chevron.up", "chevron.down", "chevron.right", "chevron.left", "chevron.up.chevron.down",
        "arrow.up", "arrow.down", "stop.fill", "mic.fill", "gearshape", "info.circle", "square.and.arrow.up", "doc.on.doc",
    ].compactMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil)?.accessibilityDescription })

    /// A name that only repeats the symbol drawn there, or has no letter or digit in it.
    private static func isMeaningless(_ name: String) -> Bool {
        if !name.contains(where: { $0.isLetter || $0.isNumber }) { return true }
        if controlSymbols.contains(name) && !ownWords.contains(name) { return true }
        return name == name.lowercased() && !name.contains(" ") && NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil
    }

    /// Every text of Pippa's in the language of this run. An image with another name got it from its symbol (“Calendar with
    /// exclamation mark badge”): a picture beside words that already say it.
    private static let ownWords: Set<String> = {
        let language = Bundle.module.preferredLocalizations.first ?? "en"
        let tables = Bundle.module.urls(forResourcesWithExtension: "strings", subdirectory: nil, localization: language) ?? []
        return Set(tables.flatMap { (NSDictionary(contentsOf: $0) as? [String: String]).map { Array($0.values) } ?? [] })
    }()

    private static func problems(in found: [Element]) -> [String] {
        func place(_ element: Element) -> String { "\(Int(element.frame.minX)),\(Int(element.frame.minY)) \(Int(element.frame.width))×\(Int(element.frame.height))" }
        var problems: [String] = []
        for element in found {
            if actionable.contains(element.role) {
                if element.name.isEmpty { problems.append("no name: \(element.role) value “\(element.value.prefix(40))” help “\(element.help.prefix(60))” at \(place(element))") }
                else if isMeaningless(element.name) { problems.append("only a symbol: \(element.role) “\(element.name)” at \(place(element))") }
            } else if element.role == "AXImage" {
                if element.name.isEmpty { problems.append("image without meaning is read out at \(place(element))") }
                else if !ownWords.contains(element.name) { problems.append("image read as its symbol: “\(element.name)” at \(place(element))") }
            } else if !element.name.isEmpty, !element.name.contains(where: { $0.isLetter || $0.isNumber }) {
                problems.append("decoration read out: “\(element.name)” at \(place(element))")
            }
        }
        // Side by side or one directly above the other.
        let buttons = found.filter { actionable.contains($0.role) && !$0.name.isEmpty }
        for (index, first) in buttons.enumerated() {
            for second in buttons.dropFirst(index + 1) where first.name == second.name && first.value == second.value && first.help == second.help {
                let near = first.frame.insetBy(dx: -12, dy: -4).intersects(second.frame)
                // The system's search field has a button of its own inside it.
                if near, first.subrole != "AXSearchField", second.subrole != "AXSearchField", !first.frame.contains(second.frame), !second.frame.contains(first.frame) {
                    problems.append("two named “\(first.name)” side by side at \(place(first)) and \(place(second))")
                }
            }
        }
        return problems
    }
}
