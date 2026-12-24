import AppKit
import PippaCore
import SwiftUI

/// Consecutive paragraphs, headings, lists and quotes of an answer, or one block of code, as one text. It grows at its
/// end only: what is laid out above stays where it is, and the newest words fade in.
@MainActor
final class AnswerTextModel {
    /// The number of its first block.
    let id: Int
    /// Code keeps its lines and scrolls sideways.
    let wraps: Bool
    let storage = NSTextStorage()
    /// Length of the text no later word can change, and what follows it as it was last set.
    private var fixed = 0
    private var open = NSAttributedString()
    private var young: [(range: NSRange, born: Double)] = []
    private var marks: [String] = []
    private var views = NSHashTable<AnswerTextView>.weakObjects()
    /// Seconds until a new word has its full colour.
    private static let fade = 0.2

    init(id: Int, wraps: Bool = true) {
        self.id = id
        self.wraps = wraps
    }

    /// Text from `fixed` on: `closed` stays for good, `open` may still change. `born`: new words fade in from then.
    func set(closed: NSAttributedString, open: NSAttributedString, born: Double?) {
        let new = NSMutableAttributedString(attributedString: closed)
        new.append(open)
        let old = self.open
        var same = 0
        // What is on screen stays untouched; the storage only sees what differs.
        let common = (old.string as NSString).commonPrefix(with: new.string, options: .literal).utf16.count
        while same < common {
            var a = NSRange(), b = NSRange()
            guard (old.attributes(at: same, effectiveRange: &a) as NSDictionary).isEqual(to: new.attributes(at: same, effectiveRange: &b)) else { break }
            same = min(NSMaxRange(a), NSMaxRange(b), common)
        }
        // Never inside an emoji or a letter with its accent.
        if same < new.length, same > 0 { same = min(same, (new.string as NSString).rangeOfComposedCharacterSequence(at: same).location) }
        if same < old.length || same < new.length {
            let before = storage.length
            storage.beginEditing()
            storage.replaceCharacters(in: NSRange(location: fixed + same, length: storage.length - fixed - same),
                                      with: new.attributedSubstring(from: NSRange(location: same, length: new.length - same)))
            storage.endEditing()
            if let born, storage.length > before { young.append((NSRange(location: before, length: storage.length - before), born)) }
            for view in views.allObjects { view.textChanged() }
        }
        fixed += closed.length
        self.open = open
        if born == nil { settle() }
    }

    /// The text is set again from its beginning; what stays the same is not touched.
    func restart() {
        open = NSAttributedString(attributedString: storage)
        fixed = 0
        settle()
    }

    /// Dates she worked out herself, marked in the text. Marks are not part of the text: copying leaves them out.
    func mark(_ words: [String]) {
        guard words != marks else { return }
        marks = words
        for manager in storage.layoutManagers { decorate(manager) }
    }

    /// The newest words on their way to their full colour. Returns whether some still are.
    func fadeIn(at now: Double) -> Bool {
        guard !young.isEmpty else { return false }
        for (range, born) in young where NSMaxRange(range) <= storage.length {
            let share = min(1, max(0, (now - born) / Self.fade))
            for manager in storage.layoutManagers {
                if share >= 1 { manager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: range); continue }
                storage.enumerateAttribute(.foregroundColor, in: range) { color, part, _ in
                    guard let color = color as? NSColor else { return }
                    manager.addTemporaryAttribute(.foregroundColor, value: color.withAlphaComponent(color.alpha * (0.25 + 0.75 * share)), forCharacterRange: part)
                }
            }
        }
        young.removeAll { now - $0.born >= Self.fade || NSMaxRange($0.range) > storage.length }
        return !young.isEmpty
    }

    /// Everything in its full colour at once.
    private func settle() {
        for (range, _) in young where NSMaxRange(range) <= storage.length {
            for manager in storage.layoutManagers { manager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: range) }
        }
        young = []
    }

    fileprivate func attach(_ view: AnswerTextView, _ manager: NSLayoutManager) {
        views.add(view)
        storage.addLayoutManager(manager)
        if !marks.isEmpty { decorate(manager) }
    }

    fileprivate func detach(_ view: AnswerTextView) {
        views.remove(view)
        if let manager = view.layoutManager { storage.removeLayoutManager(manager) }
    }

    private func decorate(_ manager: NSLayoutManager) {
        let all = NSRange(location: 0, length: storage.length), text = storage.string as NSString
        manager.removeTemporaryAttribute(.backgroundColor, forCharacterRange: all)
        manager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: all)
        for mark in marks where !mark.isEmpty {
            var from = 0
            while true {
                let found = text.range(of: mark, options: .literal, range: NSRange(location: from, length: text.length - from))
                guard found.location != NSNotFound else { break }
                manager.addTemporaryAttributes([.backgroundColor: NSColor(Theme.needTint), .foregroundColor: NSColor(Theme.need)], forCharacterRange: found)
                from = NSMaxRange(found)
            }
        }
    }
}

private extension NSColor {
    /// The colour's own opacity in the appearance being drawn.
    var alpha: CGFloat { usingColorSpace(.sRGB)?.alphaComponent ?? 1 }
}

/// Shows an `AnswerTextModel`: selectable across paragraphs, never editable. The height is its own; SwiftUI is asked
/// for a new one only when a line was added.
final class AnswerTextView: NSTextView {
    private(set) var model: AnswerTextModel!
    private var size = CGSize.zero
    private var sizeIsCurrent = false

    convenience init(model: AnswerTextModel) {
        let manager = NSLayoutManager(), container = NSTextContainer(size: NSSize(width: model.wraps ? Layout.column : 1e6, height: 1e7))
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        self.init(frame: .zero, textContainer: container)
        self.model = model
        model.attach(self, manager)
        isEditable = false
        isSelectable = true
        drawsBackground = false
        textContainerInset = .zero
        isVerticallyResizable = false
        isHorizontallyResizable = false
        autoresizingMask = []
        // Colours are in the text itself.
        linkTextAttributes = [.cursor: NSCursor.pointingHand]
        displaysLinkToolTips = true
        setContentHuggingPriority(.required, for: .vertical)
    }

    func detach() { AnswerSelectionBar.shared.hide(for: self); model.detach(self) }

    /// The size in a column of `width`. Laid out again only for another width; new words extend what is there.
    func fittingSize(width: CGFloat?) -> CGSize {
        guard let container = textContainer, let manager = layoutManager else { return .zero }
        if model.wraps, let width, width.isFinite, width > 1 {
            if container.size.width != width { container.size.width = width; sizeIsCurrent = false }
        }
        if !sizeIsCurrent {
            manager.ensureLayout(for: container)
            let used = manager.usedRect(for: container)
            size = CGSize(width: model.wraps ? container.size.width : used.maxX.rounded(.up) + 1, height: used.maxY.rounded(.up))
            sizeIsCurrent = true
        }
        return model.wraps && width == 0 ? CGSize(width: 0, height: size.height) : size
    }

    fileprivate func textChanged() {
        let before = size
        sizeIsCurrent = false
        if fittingSize(width: nil) != before { invalidateIntrinsicContentSize() }
    }

    /// The selected words as the person reads them: without the tabs around a list's signs.
    var selectedText: String {
        guard let storage = textStorage, selectedRange().length > 0 else { return "" }
        return Self.plain(storage.attributedSubstring(from: selectedRange()))
    }

    static func plain(_ text: NSAttributedString) -> String { withSigns(text).string.replacingOccurrences(of: "\u{2028}", with: "\n") }

    /// The signs of lists as part of the text instead of tabs.
    static func withSigns(_ text: NSAttributedString) -> NSAttributedString {
        let result = NSMutableAttributedString(attributedString: text)
        text.enumerateAttribute(.answerMarker, in: NSRange(location: 0, length: text.length), options: .reverse) { marker, range, _ in
            guard marker != nil else { return }
            let sign = (text.string as NSString).substring(with: range).trimmingCharacters(in: .whitespaces)
            result.replaceCharacters(in: range, with: sign.isEmpty ? "" : sign + " ")
        }
        return result
    }

    // MARK: Selection

    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [.rtf, .html, .string] }

    override func writeSelection(to pasteboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard let storage = textStorage, selectedRange().length > 0 else { return false }
        let passage = storage.attributedSubstring(from: selectedRange())
        switch type {
        case .string: return pasteboard.setString(Self.plain(passage), forType: type)
        case .rtf, .html:
            guard let data = AnswerCopy.data(AnswerCopy.formatted(passage), type == .rtf ? .rtf : .html) else { return false }
            return pasteboard.setData(data, forType: type)
        default: return false
        }
    }

    /// The button is down: the bar waits until the selection is made.
    private var selecting = false

    override func mouseDown(with event: NSEvent) {
        selecting = true
        AnswerSelectionBar.shared.hide()
        super.mouseDown(with: event)
        selecting = false
        if selectedRange().length > 0 { AnswerSelectionBar.shared.offer(for: self) }
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        let before = selectedRange()
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        guard !selecting, !stillSelecting, selectedRange() != before else { return }
        if selectedRange().length == 0 { AnswerSelectionBar.shared.hide(for: self) } else { AnswerSelectionBar.shared.offer(for: self) }
    }

    /// The system's menu keeps all it has; ours come first and the bar makes way for it.
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event)
        AnswerSelectionBar.shared.hide()
        if let menu, selectedRange().length > 0 { addSteps(to: menu) }
        return menu
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(askAboutSelection(_:)): selectedRange().length > 0
        case #selector(addSelectionToReminders(_:)): selectedRange().length > 0 && answer != nil
        default: super.validateUserInterfaceItem(item)
        }
    }

    /// Esc puts the bar away and leaves the selection.
    override func cancelOperation(_ sender: Any?) {
        if AnswerSelectionBar.shared.isShown { AnswerSelectionBar.shared.hide() } else { nextResponder?.tryToPerform(#selector(cancelOperation(_:)), with: sender) }
    }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        guard selectedRange().length > 0 else { return super.accessibilityCustomActions() }
        return [NSAccessibilityCustomAction(name: T("Ask About This", table: "Answers"), target: self, selector: #selector(askAboutSelection(_:))),
                NSAccessibilityCustomAction(name: T("Add to Reminders", table: "Answers"), target: self, selector: #selector(addSelectionToReminders(_:)))]
    }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: fittingSize(width: nil).height) }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard let manager = layoutManager, let container = textContainer, let storage = textStorage, storage.length > 0 else { return }
        let shown = manager.characterRange(forGlyphRange: manager.glyphRange(forBoundingRect: rect, in: container), actualGlyphRange: nil)
        storage.enumerateAttribute(.answerQuote, in: shown) { quote, range, _ in
            guard quote != nil else { return }
            var whole = NSRange()
            _ = storage.attribute(.answerQuote, at: range.location, longestEffectiveRange: &whole, in: NSRange(location: 0, length: storage.length))
            let glyphs = manager.glyphRange(forCharacterRange: whole, actualCharacterRange: nil)
            guard glyphs.length > 0 else { return }
            let first = manager.lineFragmentUsedRect(forGlyphAt: glyphs.location, effectiveRange: nil)
            let last = manager.lineFragmentUsedRect(forGlyphAt: NSMaxRange(glyphs) - 1, effectiveRange: nil)
            NSColor(Theme.fill3).setFill()
            // A line that another one follows ends with its line spacing.
            let end = NSMaxRange(whole) < storage.length ? last.maxY - Typo.reading : last.maxY
            NSBezierPath(roundedRect: NSRect(x: 0, y: first.minY, width: AnswerTextStyle.quoteBar, height: end - first.minY), xRadius: 1.5, yRadius: 1.5).fill()
        }
    }

    override func clicked(onLink link: Any, at charIndex: Int) {
        if let url = link as? URL ?? (link as? String).flatMap(URL.init(string:)) { AnswerLink.open(url) }
    }

    /// One selection in the window at a time, as in every reading view.
    override func resignFirstResponder() -> Bool {
        let resigns = super.resignFirstResponder()
        if resigns, selectedRange().length > 0 { setSelectedRange(NSRange(location: selectedRange().location, length: 0)) }
        return resigns
    }
}

struct AnswerText: NSViewRepresentable {
    var model: AnswerTextModel

    func makeNSView(context: Context) -> AnswerTextView { AnswerTextView(model: model) }
    func updateNSView(_ view: AnswerTextView, context: Context) {}
    static func dismantleNSView(_ view: AnswerTextView, coordinator: ()) { view.detach() }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: AnswerTextView, context: Context) -> CGSize? {
        nsView.fittingSize(width: proposal.width)
    }
}
