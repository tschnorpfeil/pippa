import AppKit
import PippaCore
import SwiftUI

/// What can be done with a passage selected in an answer, beside it: ask about it, copy it, add it to Reminders. It
/// comes when the selection is made, not while it is dragged, moves with the text, and goes with the selection. The
/// same steps are in the menu of a right click and, for the keyboard, in the Edit menu.
@MainActor
final class SelectionBar {
    static let shared = SelectionBar()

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
        let bar = SelectionBarHost(rootView: SelectionBarView(canRemind: text.answer != nil) { [weak self] in self?.run($0) })
        bar.frame.size = bar.fittingSize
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

    /// Above the selection, below it when there is no room, and never outside what is in sight.
    func place() {
        guard let source, let bar else { return }
        guard let scroll = source.page, let lines = source.selectedLines else { return hide() }
        let first = scroll.convert(lines.first, from: source), last = scroll.convert(lines.last, from: source)
        let size = bar.frame.size
        var room = scroll.bounds
        room.origin.y += scroll.contentInsets.top
        room.size.height -= scroll.contentInsets.top + scroll.contentInsets.bottom
        room = room.insetBy(dx: Space.m, dy: Space.m)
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
    var run: (Action) -> Void
    private let copiedState = State(initialValue: false)

    init(canRemind: Bool = true, run: @escaping (Action) -> Void) { self.canRemind = canRemind; self.run = run }

    var body: some View {
        let copied = copiedState.wrappedValue
        HStack(spacing: Space.xxs) {
            SelectionBarItem(title: T("Ask About This", table: "Answers"), symbol: "text.quote", keys: "⇧⌘A") { run(.ask) }
            SelectionBarItem(title: copied ? T("Copied", table: "App") : T("Copy", table: "App"), symbol: copied ? "checkmark" : "doc.on.doc", keys: "⌘C") {
                copiedState.wrappedValue = true
                run(.copy)
            }
            if canRemind {
                SelectionBarItem(title: T("Add to Reminders", table: "Answers"), symbol: "checklist", keys: "⇧⌘R") { run(.remind) }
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
    var action: () -> Void
    private let hoverState = State(initialValue: false)

    init(title: String, symbol: String, keys: String, action: @escaping () -> Void) {
        self.title = title; self.symbol = symbol; self.keys = keys; self.action = action
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
        Button(action: action) {
            HStack(spacing: Space.s) {
                Image(systemName: symbol).font(Typo.caption.weight(.medium)).foregroundStyle(Theme.ink2)
                    .contentTransition(.symbolEffect(.replace))
                Text(title).lineLimit(1)
            }
            .font(Typo.footnote.weight(.medium)).foregroundStyle(Theme.ink)
            .padding(.horizontal, Space.ml).frame(height: 28)
            .background(hoverState.wrappedValue ? Theme.fill2 : .clear, in: shape)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovering in withAnimation(Theme.quick) { hoverState.wrappedValue = hovering } }
        .help(title + " " + keys)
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
        SelectionBar.shared.hide()
        ChatModel.shared.askAbout(quote: passage)
    }

    @objc func addSelectionToReminders(_ sender: Any?) {
        guard let answer else { return }
        let passage = selectedText
        SelectionBar.shared.hide()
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
        for item in [ask, remind] { item.keyEquivalentModifierMask = [.command, .shift] }
        return [.separator(), ask, remind]
    }
}
