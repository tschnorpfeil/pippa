import AppKit
import PippaCore
import SwiftUI

/// A draft that is only text in the answer: corrected right here, then copied or opened as a new email. The correction goes
/// into the answer; what was written first stays one click away. Nothing of it is in Mail yet (`MailDraftCardView` shows a draft Mail has).
struct DraftCardView: View {
    var artifact: Artifact
    var block: Int
    /// The island is for reading: a long text starts folded, so the buttons stay in reach.
    var island = false
    /// In the panel: without a card around it.
    var large = false
    @Environment(\.answer) private var answer
    private let originalState = State(initialValue: false)
    private let expandedState = State(initialValue: false)
    private let copiedState = State(initialValue: false)
    private let hoverState = State(initialValue: false)

    private var edit: DraftEdit { answer?.draft(block, source: artifact.source) ?? DraftEdit(block: block, source: artifact.source) }
    private var original: DraftEdit { DraftEdit(block: block, source: edit.source) }
    private var showsOriginal: Bool { originalState.wrappedValue && edit.isChanged }
    private var shown: DraftEdit { showsOriginal ? original : edit }
    private var editable: Bool { !island && !showsOriginal && artifact.complete && answer.map { !$0.live } == true }

    var body: some View {
        if large {
            content
        } else {
            content.resultCard().onHover { hovering in withAnimation(Theme.quick) { hoverState.wrappedValue = hovering } }
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !large { header }
            fields
            text
            actions
        }
        .accessibilityElement(children: .contain)
    }

    private var header: some View {
        HStack(spacing: Space.m) {
            CardSymbol(symbol: "square.and.pencil")
            Text(T("Draft", table: "Artifacts")).font(Typo.headline).foregroundStyle(Theme.ink).lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: Space.s)
            if let answer, !answer.live, !island {
                HStack(spacing: Space.xxs) {
                    ArtifactExportButton(kind: .draft) { [edit] in ArtifactExport(draft: edit) }
                    GhostButton(title: T("Enlarge", table: "Artifacts"), symbol: "arrow.up.left.and.arrow.down.right", compact: true) {
                        ArtifactLibrary.shared.open(answer.version(block), in: answer.chat)
                    }
                }
                .opacity(hoverState.wrappedValue ? 1 : 0)
            }
        }
        .padding(.horizontal, Space.card).padding(.top, Space.l).padding(.bottom, Space.s)
    }

    // MARK: To and subject

    @ViewBuilder private var fields: some View {
        // A letter or a chat message has neither line and gets none.
        if !original.to.isEmpty || !original.subject.isEmpty || !edit.to.isEmpty || !edit.subject.isEmpty {
            VStack(alignment: .leading, spacing: Space.xs) {
                field(T("To", table: "Artifacts"), shown.to) { change { $0.to = $1 }($0) }
                field(T("Subject", table: "Artifacts"), shown.subject) { change { $0.subject = $1 }($0) }
            }
            .padding(.horizontal, Space.card).padding(.top, Space.xs).padding(.bottom, Space.s)
        }
    }

    @ViewBuilder private func field(_ name: String, _ value: String, set: @escaping (String) -> Void) -> some View {
        if editable || !value.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                Text(name).font(Typo.footnote).foregroundStyle(Theme.ink3).frame(minWidth: 44, alignment: .leading)
                if editable {
                    // A long address goes on in the next line rather than out of sight.
                    TextField(name, text: Binding(get: { value }, set: set), prompt: Text(verbatim: "–"), axis: .vertical)
                        .lineLimit(1...3)
                        .textFieldStyle(.plain).labelsHidden()
                        .font(Typo.callout.weight(.medium)).foregroundStyle(Theme.ink)
                } else {
                    Text(value).font(Typo.callout.weight(.medium)).foregroundStyle(Theme.ink).lineLimit(2)
                }
            }
        }
    }

    private func change(_ apply: @escaping (inout DraftEdit, String) -> Void) -> (String) -> Void {
        { value in
            guard let answer, editable else { return }
            var draft = edit
            apply(&draft, value)
            if draft != edit { answer.chat.edit(draft, in: answer.message) }
        }
    }

    // MARK: Text

    private var folds: Bool { island && (shown.body.count > 160 || shown.body.split(separator: "\n", omittingEmptySubsequences: false).count > 3) }

    @ViewBuilder private var text: some View {
        if !shown.body.isEmpty || editable {
            VStack(alignment: .leading, spacing: Space.xs) {
                Group {
                    if editable {
                        DraftEditor(text: shown.body) { change { $0.body = $1 }($0) }
                    } else {
                        Text(shown.body).font(Typo.callout).foregroundStyle(folds && !expandedState.wrappedValue ? Theme.ink2 : Theme.ink).lineSpacing(3)
                            .lineLimit(folds && !expandedState.wrappedValue ? 3 : nil)
                            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Space.ml).padding(.vertical, Space.m)
                .background(Theme.fill, in: RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
                if folds {
                    let expanded = expandedState.wrappedValue
                    Button { withAnimation(Theme.quick) { expandedState.wrappedValue.toggle() } } label: {
                        HStack(spacing: Space.xs) {
                            Text(expanded ? T("Show less", table: "Views") : T("Show full draft", table: "Views"))
                            Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.scaled(size: 10, weight: .semibold))
                        }
                        .font(Typo.footnote.weight(.medium)).foregroundStyle(Theme.ink2).padding(.vertical, 2)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, Space.card).padding(.bottom, Space.m)
        }
    }

    // MARK: Actions

    private var actions: some View {
        ViewThatFits(in: .horizontal) { actions(compact: false); actions(compact: true) }
            .padding(.horizontal, Space.card).padding(.bottom, Space.l)
    }

    private func actions(compact: Bool) -> some View {
        HStack(spacing: Space.s) {
            let actions = shown.text.actions
            ForEach(actions, id: \.self) { action in
                switch action {
                case .openInMail:
                    ActionPill(title: T("Open in Mail", table: "Views"), primary: action == actions.first) {
                        // With PIPPA_DEMO=1 nothing (no real apps).
                        guard ProcessInfo.processInfo.environment["PIPPA_DEMO"] != "1", let url = shown.text.mailURL else { return }
                        NSWorkspace.shared.open(url)
                    }
                case .copy:
                    ActionPill(title: copiedState.wrappedValue ? T("Copied", table: "App") : T("Copy text", table: "Views"), primary: action == actions.first) {
                        CopyButton.copy(shown.body, flag: copiedState)
                    }
                }
            }
            Spacer(minLength: 0)
            if edit.isChanged, !island {
                GhostButton(title: showsOriginal ? T("Show My Version", table: "Artifacts") : T("Show Original", table: "Artifacts"),
                            symbol: showsOriginal ? "pencil" : "clock.arrow.circlepath", compact: compact) {
                    withAnimation(Theme.quick) { originalState.wrappedValue.toggle() }
                }
            }
        }
    }
}

/// Plain text as tall as it is, with the Mac's own Undo and spelling. The text belongs to the conversation: it is set
/// here only when it changed somewhere else, so the insertion point stays.
private struct DraftEditor: NSViewRepresentable {
    var text: String
    var changed: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSTextView {
        let view = NSTextView(usingTextLayoutManager: false)
        view.delegate = context.coordinator
        view.isRichText = false
        view.importsGraphics = false
        view.allowsUndo = true
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.isVerticallyResizable = false
        view.font = .systemFont(ofSize: 13)
        view.textColor = NSColor(Theme.ink)
        view.insertionPointColor = NSColor(Theme.accent)
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 3
        view.defaultParagraphStyle = style
        view.typingAttributes = [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor(Theme.ink), .paragraphStyle: style]
        view.setAccessibilityLabel(T("Draft", table: "Artifacts"))
        // Files dropped on the window belong to the conversation.
        view.unregisterDraggedTypes()
        return view
    }

    func updateNSView(_ view: NSTextView, context: Context) {
        context.coordinator.changed = changed
        guard view.string != text, !view.hasMarkedText() else { return }
        view.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: view.typingAttributes))
        // Steps back belong to the text that was here.
        context.coordinator.undo.removeAllActions()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: NSTextView, context: Context) -> CGSize? {
        let width = proposal.width.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 400
        let text = NSAttributedString(string: view.string.isEmpty || view.string.hasSuffix("\n") ? view.string + " " : view.string, attributes: view.typingAttributes)
        let height = text.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading]).height
        return CGSize(width: width, height: max(20, height.rounded(.up) + 2))
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var changed: (String) -> Void = { _ in }
        let undo = UndoManager()
        func undoManager(for view: NSTextView) -> UndoManager? { undo }
        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView, !view.hasMarkedText() else { return }
            changed(view.string)
        }
    }
}
