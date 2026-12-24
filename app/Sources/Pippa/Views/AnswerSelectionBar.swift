import AppKit
import PippaCore
import SwiftUI

/// What can be done with a passage selected in an answer, beside it: ask about it, copy it, add it to Reminders. It
/// comes when the selection is made, not while it is dragged, moves with the text, and goes with the selection. The
/// same steps are in the menu of a right click and, for the keyboard, in the Edit menu.
@MainActor
final class AnswerSelectionBar {
    static let shared = AnswerSelectionBar()

    private weak var source: AnswerTextView?
    private var bar: SelectionBarHost?
    private var arriving: Task<Void, Never>?
    private var leaving: Task<Void, Never>?
    private var scrolling: NSObjectProtocol?
    private static let gap: CGFloat = Space.m

    var isShown: Bool { bar != nil }

    /// Shows the bar for the selection of `text` in a moment: a second click selects a word, a third a paragraph.
    func offer(for text: AnswerTextView) {
        arriving?.cancel()
        arriving = Task { [weak self, weak text] in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled, let self, let text, !text.selectedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            self.show(for: text)
        }
    }

    func hide(for text: AnswerTextView? = nil) {
        if let text, source !== text { return }
        arriving?.cancel()
        arriving = nil
        leaving?.cancel()
        leaving = nil
        source = nil
        if let scrolling { NotificationCenter.default.removeObserver(scrolling) }
        scrolling = nil
        guard let bar else { return }
        self.bar = nil
        guard !Theme.reduceMotion else { return bar.removeFromSuperview() }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            bar.animator().alphaValue = 0
        } completionHandler: { MainActor.assumeIsolated { bar.removeFromSuperview() } }
    }

    private func show(for text: AnswerTextView) {
        guard let scroll = text.page else { return }
        if source === text, bar != nil { return place() }
        hide()
        source = text
        let bar = SelectionBarHost.fitting(Self.room(in: scroll).width, canRemind: text.answer != nil) { [weak self] in self?.run($0) }
        bar.alphaValue = 0
        // On the page's own scroll view: over the text, under the window's bar and the composer.
        scroll.addSubview(bar)
        self.bar = bar
        scroll.contentView.postsBoundsChangedNotifications = true
        scrolling = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.place() }
        }
        place()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Theme.reduceMotion ? 0 : 0.16
            bar.animator().alphaValue = 1
        }
    }

    /// What is in sight of the conversation: not under the window's bar, the composer, the sidebar or the panel.
    private static func room(in scroll: NSScrollView) -> NSRect {
        var room = scroll.bounds
        let insets = scroll.contentInsets
        room.origin.x += insets.left; room.size.width -= insets.left + insets.right
        room.origin.y += insets.top; room.size.height -= insets.top + insets.bottom
        return room.insetBy(dx: Space.m, dy: Space.m)
    }

    /// Above the selection, below it when there is no room, and never outside what is in sight.
    func place() {
        guard let source, let bar else { return }
        guard let scroll = source.page, let lines = source.selectedLines else { return hide() }
        let first = scroll.convert(lines.first, from: source), last = scroll.convert(lines.last, from: source)
        let size = bar.frame.size, room = Self.room(in: scroll)
        bar.isHidden = last.maxY < room.minY || first.minY > room.maxY
        var y = first.minY - Self.gap - size.height
        if y < room.minY { y = last.maxY + Self.gap }
        // Longer than the window: at its top, over the selection.
        if y + size.height > room.maxY { y = room.minY }
        let x = min(max(first.midX - size.width / 2, room.minX), max(room.minX, room.maxX - size.width))
        bar.setFrameOrigin(NSPoint(x: x.rounded(), y: y.rounded()))
    }

    private func run(_ action: SelectionBarView.Action) {
        guard let source else { return }
        switch action {
        case .ask: source.askAboutSelection(nil)
        case .remind: source.addSelectionToReminders(nil)
        case .copy:
            source.copy(nil)
            // The check mark is seen, then the bar goes; the selection stays.
            leaving = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(900))
                if !Task.isCancelled { self?.hide() }
            }
        }
    }
}

/// Never takes the keyboard: the selection would go with it.
final class SelectionBarHost: NSHostingView<SelectionBarView> {
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

    /// With its words where they fit, otherwise with symbols for the two steps everyone knows.
    static func fitting(_ width: CGFloat, canRemind: Bool, run: @escaping (SelectionBarView.Action) -> Void) -> SelectionBarHost {
        let bar = SelectionBarHost(rootView: SelectionBarView(canRemind: canRemind, run: run))
        bar.frame.size = bar.fittingSize
        if bar.frame.width > width {
            bar.rootView = SelectionBarView(canRemind: canRemind, compact: true, run: run)
            bar.frame.size = bar.fittingSize
        }
        return bar
    }

    required init(rootView: SelectionBarView) {
        super.init(rootView: rootView)
        safeAreaRegions = []
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }
}

struct SelectionBarView: View {
    enum Action { case ask, copy, remind }
    /// A passage of an answer, not of a card.
    var canRemind = true
    var compact = false
    var run: (Action) -> Void
    private let copiedState = State(initialValue: false)

    init(canRemind: Bool = true, compact: Bool = false, run: @escaping (Action) -> Void) { self.canRemind = canRemind; self.compact = compact; self.run = run }

    var body: some View {
        let copied = copiedState.wrappedValue
        HStack(spacing: Space.xxs) {
            SelectionBarItem(title: T("Ask About This", table: "Answers"), symbol: "text.quote", keys: "⇧⌘A") { run(.ask) }
            SelectionBarItem(title: copied ? T("Copied", table: "App") : T("Copy", table: "App"), symbol: copied ? "checkmark" : "doc.on.doc", keys: "⌘C", compact: compact) {
                copiedState.wrappedValue = true
                run(.copy)
            }
            if canRemind {
                SelectionBarItem(title: T("Add to Reminders", table: "Answers"), symbol: "checklist", keys: "⌥⌘R", compact: compact) { run(.remind) }
            }
        }
        .padding(Space.xs)
        .fixedSize()
        .glass(Radius.control + Space.xs)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(T("Selected text", table: "Answers"))
    }
}

private struct SelectionBarItem: View {
    var title: String
    var symbol: String
    var keys: String
    var compact = false
    var action: () -> Void
    private let hoverState = State(initialValue: false)

    init(title: String, symbol: String, keys: String, compact: Bool = false, action: @escaping () -> Void) {
        self.title = title; self.symbol = symbol; self.keys = keys; self.compact = compact; self.action = action
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
        Button(action: action) {
            HStack(spacing: Space.s) {
                Image(systemName: symbol).font(Typo.caption.weight(.medium)).foregroundStyle(Theme.ink2)
                    .contentTransition(.symbolEffect(.replace))
                if !compact { Text(title).lineLimit(1) }
            }
            .font(Typo.footnote.weight(.medium)).foregroundStyle(Theme.ink)
            .padding(.horizontal, Space.ml).frame(height: 28)
            .background(hoverState.wrappedValue ? Theme.fill2 : .clear, in: shape)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovering in withAnimation(Theme.quick) { hoverState.wrappedValue = hovering } }
        .help(title + " " + keys)
        .accessibilityLabel(title)
    }
}

// MARK: The text it belongs to

extension AnswerTextView {
    /// The answer these words belong to.
    var answer: UUID? {
        var view = superview
        while let current = view { if let body = current as? AnswerBodyView { return body.message }; view = current.superview }
        return nil
    }

    /// The scroll view of the conversation; a block of code scrolls sideways in one of its own.
    var page: NSScrollView? {
        var view = superview
        while let current = view { if let body = current as? AnswerBodyView { return body.enclosingScrollView }; view = current.superview }
        return nil
    }

    /// The first and the last line of the selection.
    var selectedLines: (first: NSRect, last: NSRect)? {
        let range = selectedRange()
        guard range.length > 0, let manager = layoutManager, let container = textContainer else { return nil }
        let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        guard glyphs.length > 0 else { return nil }
        func line(_ glyph: Int) -> NSRect {
            var line = NSRange()
            manager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: &line)
            return manager.boundingRect(forGlyphRange: NSIntersectionRange(line, glyphs), in: container)
        }
        return (line(glyphs.location), line(NSMaxRange(glyphs) - 1))
    }

    @objc func askAboutSelection(_ sender: Any?) {
        let passage = selectedText
        AnswerSelectionBar.shared.hide()
        ChatModel.shared.askAbout(quote: passage)
    }

    @objc func addSelectionToReminders(_ sender: Any?) {
        guard let answer else { return }
        let passage = selectedText
        AnswerSelectionBar.shared.hide()
        ChatModel.shared.addReminder(passage, from: answer)
    }

    /// The two steps on top of the system's own menu for text.
    func addSteps(to menu: NSMenu) {
        let ask = NSMenuItem(title: T("Ask About This", table: "Answers"), action: #selector(askAboutSelection(_:)), keyEquivalent: "")
        let remind = NSMenuItem(title: T("Add to Reminders", table: "Answers"), action: #selector(addSelectionToReminders(_:)), keyEquivalent: "")
        for (index, item) in [ask, remind, .separator()].enumerated() {
            if !item.isSeparatorItem { item.target = self }
            menu.insertItem(item, at: index)
        }
    }

    /// For the Edit menu, which works on whatever text has the keyboard.
    static func menuItems() -> [NSMenuItem] {
        let ask = NSMenuItem(title: T("Ask About Selection", table: "Answers"), action: #selector(askAboutSelection(_:)), keyEquivalent: "a")
        let remind = NSMenuItem(title: T("Add Selection to Reminders", table: "Answers"), action: #selector(addSelectionToReminders(_:)), keyEquivalent: "r")
        ask.keyEquivalentModifierMask = [.command, .shift]
        remind.keyEquivalentModifierMask = [.command, .option]
        return [.separator(), ask, remind]
    }
}
