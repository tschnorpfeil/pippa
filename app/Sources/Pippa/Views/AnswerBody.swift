import AppKit
import PippaCore
import SwiftUI

/// The words, tables, code and pictures of one answer, one below the other. AppKit stacks them: thirty times a second
/// through SwiftUI would lay out the whole window each time. SwiftUI only hears when the answer needs more room, and
/// while it comes in the room is reserved a third of a window ahead, so the text stands still while it is read.
struct AnswerBody: NSViewRepresentable {
    var text: String
    var highlights: [String]
    var style: MarkdownStyle
    var live: Bool
    var reserves = true
    var words: LiveWords?
    var message: UUID?

    func makeCoordinator() -> AnswerFlow { AnswerFlow() }

    func makeNSView(context: Context) -> AnswerBodyView { AnswerBodyView(flow: context.coordinator, style: style) }

    func updateNSView(_ view: AnswerBodyView, context: Context) {
        context.coordinator.show(text, highlights: highlights, style: style, live: live, words: words)
        view.message = message
        view.answer = context.environment.answer
        view.show(context.coordinator.parts, reserves: live && reserves)
    }

    static func dismantleNSView(_ view: AnswerBodyView, coordinator: AnswerFlow) { view.takeDown() }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: AnswerBodyView, context: Context) -> CGSize? {
        nsView.size(for: proposal.width)
    }
}

final class AnswerBodyView: NSView {
    /// Lines of room kept ahead of a running answer. The page moves on once per this many lines, not with every one.
    static let reserve: CGFloat = 11 * 22

    private struct Row {
        var part: AnswerFlow.Part
        var view: NSView
    }

    var message: UUID?
    /// What the boxes, drafts and tables of this answer work with. Each block has a SwiftUI graph of its own, so it is
    /// handed on by hand.
    var answer: AnswerContext? { didSet { if answer != oldValue { for row in rows { (row.view as? AnswerBlockHost)?.answer = answer } } } }
    private let flow: AnswerFlow
    private let style: MarkdownStyle
    private var rows: [Row] = []
    private var reserves = false
    private var width: CGFloat = Layout.column
    private var height: CGFloat = 0

    init(flow: AnswerFlow, style: MarkdownStyle) {
        self.flow = flow
        self.style = style
        super.init(frame: .zero)
        flow.changed = { [weak self] in
            guard let self else { return }
            self.show(self.flow.parts, reserves: self.reserves)
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        flow.window = window
    }

    func takeDown() {
        flow.changed = nil
        for row in rows { (row.view as? AnswerTextView)?.detach() }
    }

    func show(_ parts: [AnswerFlow.Part], reserves: Bool) {
        let before = size(for: width)
        self.reserves = reserves
        for (index, part) in parts.enumerated() {
            if index < rows.count {
                if rows[index].part.looksLike(part) { continue }
                if let host = rows[index].view as? AnswerBlockHost, host.shows(part) { host.show(part, width: width); rows[index].part = part; continue }
                remove(rows[index].view)
                rows[index] = Row(part: part, view: view(for: part))
            } else {
                rows.append(Row(part: part, view: view(for: part)))
            }
            addSubview(rows[index].view)
        }
        while rows.count > parts.count { remove(rows.removeLast().view) }
        arrange()
        if size(for: width) != before { invalidateIntrinsicContentSize() }
    }

    private func view(for part: AnswerFlow.Part) -> NSView {
        if case .text(let model) = part.content { return AnswerTextView(model: model) }
        let host = AnswerBlockHost(part: part, style: style, width: width, answer: answer)
        host.resized = { [weak self] in self?.blockResized() }
        return host
    }

    private func remove(_ view: NSView) {
        (view as? AnswerTextView)?.detach()
        view.removeFromSuperview()
    }

    /// A picture has loaded, a card was unfolded.
    private func blockResized() {
        let before = size(for: width)
        arrange()
        if size(for: width) != before { invalidateIntrinsicContentSize() }
    }

    private func arrange() {
        var y: CGFloat = 0
        for (index, row) in rows.enumerated() {
            if index > 0 { y += style.blockSpacing }
            if row.part.heading { y += style.headingSpace }
            let height = (row.view as? AnswerTextView)?.fittingSize(width: width).height ?? (row.view as? AnswerBlockHost)?.fittingHeight(width: width) ?? 0
            y += height
            // The text being written fills the reserved room: a view that grows with every line is drawn anew as a whole.
            let room = reserves && index == rows.count - 1 && row.part.isText ? reserved(y) - y : 0
            let frame = NSRect(x: 0, y: y - height, width: width, height: height + room)
            if row.view.frame != frame { row.view.frame = frame }
        }
        height = y
    }

    private func reserved(_ height: CGFloat) -> CGFloat { ((height / Self.reserve).rounded(.down) + 1) * Self.reserve }

    func size(for proposed: CGFloat?) -> CGSize {
        if let proposed, proposed.isFinite, proposed > 1, proposed != width { width = proposed; arrange() }
        let shown = reserves ? reserved(height) : height
        return CGSize(width: proposed == 0 ? 0 : width, height: shown)
    }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: size(for: nil).height) }
}

/// A table, code, a picture or a draft between the words: SwiftUI in a graph of its own, so a new row lays out this
/// table and not the window.
final class AnswerBlockHost: NSHostingView<AnswerBlockView> {
    var resized: (() -> Void)?
    private var known: CGFloat?

    private let edge: VisibleEdge
    private var scrolled: NSObjectProtocol?

    init(part: AnswerFlow.Part, style: MarkdownStyle, width: CGFloat, answer: AnswerContext?) {
        let edge = VisibleEdge()
        self.edge = edge
        super.init(rootView: AnswerBlockView(part: part, style: style, width: width, answer: answer, edge: edge))
        sizingOptions = [.intrinsicContentSize]
        // The window's bar and the composer lie over the conversation: that is the scroll view's business.
        safeAreaRegions = []
        // A block that changes by itself (a drawing that has loaded) does not reach `invalidateIntrinsicContentSize`: the
        // words around it stayed where they were, under it.
        rootView.grew = { [weak self] in self?.grew(to: $0.rounded(.up)) }
    }

    private func grew(to height: CGFloat) {
        guard let known, known != height else { return }
        self.known = height
        resized?()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    @available(*, unavailable) required init(rootView: AnswerBlockView) { fatalError() }

    var answer: AnswerContext? {
        get { rootView.answer }
        set { rootView.answer = newValue; known = nil }
    }

    // MARK: The edge of the window

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let scrolled { NotificationCenter.default.removeObserver(scrolled) }
        scrolled = nil
        guard window != nil, let clip = enclosingScrollView?.contentView else { return }
        clip.postsBoundsChangedNotifications = true
        scrolled = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.findEdge() }
        }
        findEdge()
    }

    override func setFrameOrigin(_ origin: NSPoint) {
        super.setFrameOrigin(origin)
        findEdge()
    }

    /// Only a table that passes under the window's bar hears of it (`TableView`).
    private func findEdge() {
        guard case .block(let block) = rootView.part.content, case .table = block.content, let scroll = enclosingScrollView else { return }
        let clip = scroll.contentView, top = NSPoint(x: 0, y: clip.bounds.minY + scroll.contentInsets.top)
        let y = min(max(convert(top, from: clip).y, -VisibleEdge.near), bounds.height)
        if y != edge.y { edge.y = y }
    }

    func shows(_ part: AnswerFlow.Part) -> Bool { rootView.part.id == part.id && !part.isText }

    func show(_ part: AnswerFlow.Part, width: CGFloat) {
        rootView.part = part
        rootView.width = width
        known = nil
    }

    func fittingHeight(width: CGFloat) -> CGFloat {
        if rootView.width != width { rootView.width = width; known = nil }
        if let known { return known }
        let height = intrinsicContentSize.height.rounded(.up)
        known = height
        return height
    }

    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        guard known != nil else { return }
        known = nil
        resized?()
    }
}

/// Where the conversation's visible part begins, in the block's own coordinates. A block's graph knows nothing of the scroll
/// view around it.
@MainActor @Observable
final class VisibleEdge {
    /// Further below the edge than this nothing depends on it.
    static let near: CGFloat = 32
    var y: CGFloat = -near
    nonisolated static let space = "pippa.block"
}

private struct VisibleEdgeKey: EnvironmentKey { static var defaultValue: VisibleEdge? { nil } }

extension EnvironmentValues {
    var visibleEdge: VisibleEdge? {
        get { self[VisibleEdgeKey.self] }
        set { self[VisibleEdgeKey.self] = newValue }
    }
}

struct AnswerBlockView: View {
    var part: AnswerFlow.Part
    var style: MarkdownStyle
    var width: CGFloat
    var answer: AnswerContext?
    var edge: VisibleEdge?
    var grew: ((CGFloat) -> Void)?

    var body: some View {
        Group {
            switch part.content {
            case .text: EmptyView()
            case .code(let model): CodeBlock(model: model)
            case .block(let block): MarkdownBlockView(block: block, style: style).equatable()
            }
        }
        .font(style.body)
        .foregroundStyle(Theme.ink)
        .textSelection(.enabled)
        .frame(width: width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [grew] in grew?($0) }
        .coordinateSpace(.named(VisibleEdge.space))
        .environment(\.answer, answer)
        .environment(\.visibleEdge, edge)
    }
}
