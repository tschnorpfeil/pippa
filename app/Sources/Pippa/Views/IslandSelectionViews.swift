import AppKit
import PippaCore
import SwiftUI

/// Pills from the left, wrapping onto the next row instead of leaving the island or being cut.
struct IslandFlow: SwiftUI.Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrangement(width: proposal.width ?? .infinity, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (index, frame) in arrangement(width: bounds.width, subviews: subviews).frames.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }

    private func arrangement(width: CGFloat, subviews: Subviews) -> (frames: [CGRect], size: CGSize) {
        var frames: [CGRect] = [], x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(ProposedViewSize(width: width.isFinite ? width : nil, height: nil))
            if x > 0, x + size.width > width { x = 0; y += row + spacing; row = 0 }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            row = max(row, size.height)
            widest = max(widest, x - spacing)
        }
        return (frames, CGSize(width: width.isFinite ? width : widest, height: y + row))
    }
}

/// The selected text as a card: its first words, how much it is and where it is from, and what Pippa can do with it.
struct IslandSelectionCard: View {
    let selection: SelectedText
    @ObservedObject var model: IslandSelection

    static func tasks(for text: String) -> [SelectionTask] {
        [.rewrite, .shorten, .explain, .translate(SelectionPrompt.translation(of: text)), .reply]
    }

    static func title(_ task: SelectionTask) -> String {
        switch task {
        case .rewrite: T("Rewrite", table: "Island")
        case .shorten: T("Shorten", table: "Island")
        case .explain: T("Explain", table: "Island")
        case .translate(let language): T("Translate to %@", table: "Island", IslandSelection.languageName(language))
        case .reply: T("Reply", table: "Island")
        case .own: ""
        }
    }

    static func size(_ words: Int) -> String { words == 1 ? T("1 word", table: "Island") : T("%lld words", table: "Island", words) }

    var body: some View {
        VStack(alignment: .leading, spacing: IslandStyle.buttonGap) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "text.quote").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(IslandStyle.accent).padding(.top, 2).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: selection.firstWords())
                        .font(IslandStyle.detail).foregroundStyle(IslandStyle.white(IslandStyle.primary))
                        .lineLimit(1).truncationMode(.tail)
                    Text(verbatim: selection.app.name + " · " + Self.size(selection.words))
                        .font(IslandStyle.caption).foregroundStyle(IslandStyle.white(IslandStyle.secondary))
                        .lineLimit(1).truncationMode(.middle)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(T("Selected text from %@", table: "Island", selection.app.name) + ", " + Self.size(selection.words) + ": " + selection.firstWords())
                Spacer(minLength: 0)
                IslandDismissButton(help: T("Go on without the selected text", table: "Island")) { model.end() }
            }
            .padding(.leading, 10).padding(.trailing, 4).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: IslandStyle.wellRadius, style: .continuous).fill(IslandStyle.white(0.08)))
            IslandFlow {
                ForEach(Array(Self.tasks(for: selection.text).enumerated()), id: \.offset) { index, task in
                    IslandQuickPill(title: Self.title(task)) { model.run(task) }
                        .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                        .help(Self.title(task) + " (⌘\(index + 1))")
                }
            }
        }
    }
}

/// A small ✕ at the right of a card or a line.
struct IslandDismissButton: View {
    var help: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                .foregroundStyle(IslandStyle.white(IslandStyle.secondary))
                .frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }
}

/// The finished text for the selection, exactly as Replace writes it, with Replace and Copy. `text` is `nil` when the
/// answer does not say which part of it is the text: then nothing can be replaced, and the answer shows above as usual.
struct IslandSelectionResult: View {
    let text: String?
    let answer: String
    let job: IslandSelection.Job
    @ObservedObject var model: IslandSelection
    private let copied = State(initialValue: false)
    private let place = State(initialValue: ScrollPosition())
    /// How far down the next page of the new text begins.
    private let next = State(initialValue: CGFloat(0))

    private var canReplace: Bool { text != nil && model.canReplace }
    /// A draft in the answer has a blue button of its own.
    static func showsDraft(_ answer: String) -> Bool {
        MarkdownBlock.parse(answer).contains { if case .artifact(let artifact) = $0 { artifact.kind == .draft } else { false } }
    }

    /// One sentence on what Replace does or why it is not there.
    private var remark: String? {
        if case .problem(let problem) = model.note { return IslandSelectionWords.sentence(problem) }
        guard job.task.replaces else { return nil }
        guard text != nil else {
            return job.task == .own ? nil : T("Pippa can’t tell which part is the finished text, so she won’t put it anywhere. Copy what you need.", table: "Island")
        }
        switch job.selection.placing {
        case .possible(formatted: true): return T("Replace writes plain text: bold words and links in the selection go.", table: "Island")
        case .possible: return nil
        case .notAllowed: return T("%@ doesn’t let Pippa change this text. Copy it and paste it yourself.", table: "Island", job.selection.app.name)
        case .holdsPicture: return T("The selection holds a picture that Replace would remove. Copy the text instead.", table: "Island")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: IslandStyle.buttonGap) {
            if let text {
                ScrollView {
                    Text(verbatim: text.trimmingCharacters(in: .whitespacesAndNewlines))
                        .font(IslandStyle.body).foregroundStyle(IslandStyle.white(IslandStyle.primary)).lineSpacing(2)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                .scrollIndicators(.automatic)
                .scrollPosition(place.projectedValue)
                .onScrollGeometryChange(for: ScrollGeometry.self) { $0 } action: { _, now in
                    next.wrappedValue = now.visibleRect.maxY - 30
                    if now.contentSize.height > 1, now.visibleRect.height > 1, now.visibleRect.maxY >= now.contentSize.height - 1 { model.wasSeen(text) }
                }
                // Another text starts at its top, and as unread.
                .id(text)
                .frame(maxHeight: 220)
                .fixedSize(horizontal: false, vertical: true)
                .overlay(alignment: .bottom) { if model.seen != text { MoreBelow(surface: .black, arrow: IslandStyle.white(IslandStyle.primary)) } }
                .background(RoundedRectangle(cornerRadius: IslandStyle.wellRadius, style: .continuous).fill(IslandStyle.white(0.08)))
                .accessibilityLabel(T("New text", table: "Island"))
            }
            if let remark {
                Text(remark).font(IslandStyle.small).foregroundStyle(IslandStyle.white(IslandStyle.secondary + 0.1))
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: IslandStyle.buttonGap) {
                Spacer(minLength: 0)
                Button(copied.wrappedValue ? T("Copied", table: "Island") : T("Copy", table: "Island")) {
                    model.copy(text ?? answer)
                    copied.wrappedValue = true
                }
                .buttonStyle(IslandButtonStyle(prominent: text == nil ? !Self.showsDraft(answer) : !canReplace))
                if case .problem(let problem) = model.note, let old = problem.old {
                    Button(T("Copy Old Text", table: "Island")) { model.copy(old) }.buttonStyle(IslandButtonStyle())
                }
                if canReplace, let text {
                    let isRead = model.seen == text
                    Button {
                        if isRead { model.replace(with: text) } else { place.wrappedValue.scrollTo(y: next.wrappedValue) }
                    } label: {
                        HStack(spacing: 6) {
                            Text(isRead ? T("Replace", table: "Island") : T("Show the Rest", table: "Island"))
                            Text(verbatim: "⌘R").foregroundStyle(Color.white.opacity(0.8))
                        }
                    }
                    .buttonStyle(IslandButtonStyle(prominent: true))
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(model.isBusy)
                    .help(isRead ? T("Put this in place of the selected text in %@", table: "Island", job.selection.app.name)
                          : T("Replace is here once you have seen all of the new text", table: "Island"))
                    .accessibilityLabel(isRead ? T("Replace", table: "Island") : T("Show the Rest", table: "Island"))
                }
            }
        }
        .onChange(of: text) { copied.wrappedValue = false }
    }
}

enum IslandSelectionWords {
    static func sentence(_ note: IslandSelection.Note) -> String {
        switch note {
        case .placed(let placed): T("Replaced in %@", table: "Island", placed.app.name)
        case .undone(let app): T("The old text is back in %@", table: "Island", app)
        case .problem(let problem): sentence(problem)
        }
    }

    static func sentence(_ problem: IslandSelection.Problem) -> String {
        switch problem {
        case .changed: T("The selection is no longer the same, so nothing was changed. Select the text again, or copy the new one.", table: "Island")
        case .notAllowed(let app): T("%@ doesn’t let Pippa change this text. Copy it and paste it yourself.", table: "Island", app)
        case .unclear(let app, _): T("Pippa can’t tell whether %@ took the new text. Please look at it there. You can copy the old text here.", table: "Island", app)
        case .same: T("The text already reads exactly like this.", table: "Island")
        case .undoChanged(let app, _): T("The text was changed since, so Pippa left it alone. ⌘Z in %@ can still go back.", table: "Island", app)
        case .undoUnclear(let app, _): T("Pippa can’t tell whether the old text is back. Please look at it in %@. You can copy the old text here.", table: "Island", app)
        case .undoGone(let app, _): T("Pippa can’t reach the text in %@ any more, so she can’t put the old one back. You can copy it here.", table: "Island", app)
        case .undoElsewhere(let placed): T("Click into the text in %@ first, then press Undo again.", table: "Island", placed.app.name)
        }
    }
}

/// What the last press on Replace or Undo did, on an island with nothing else to show.
struct IslandSelectionNote: View {
    let note: IslandSelection.Note
    @ObservedObject var model: IslandSelection

    var body: some View {
        switch note {
        case .placed:
            row("checkmark.circle.fill", IslandStyle.ok, IslandSelectionWords.sentence(note)) { undo }
        case .problem(.undoElsewhere):
            row("cursorarrow.click", IslandStyle.warn, IslandSelectionWords.sentence(note)) { undo }
        case .undone:
            row("arrow.uturn.backward.circle.fill", IslandStyle.accent, IslandSelectionWords.sentence(note)) { EmptyView() }
        case .problem(let problem):
            VStack(alignment: .leading, spacing: IslandStyle.buttonGap) {
                row("exclamationmark.circle", IslandStyle.warn, IslandSelectionWords.sentence(problem)) {
                    IslandDismissButton(help: T("Close", table: "App")) { model.dismissNote() }
                }
                if let old = problem.old {
                    Button(T("Copy Old Text", table: "Island")) { model.copy(old); model.dismissNote() }.buttonStyle(IslandButtonStyle())
                }
            }
        }
    }

    private var undo: some View {
        Button(T("Undo", table: "Island")) { model.undo() }
            .buttonStyle(IslandButtonStyle()).disabled(model.isBusy)
            .help(T("Put the old text back", table: "Island"))
    }

    private func row(_ symbol: String, _ tint: Color, _ text: String, @ViewBuilder _ button: () -> some View) -> some View {
        HStack(spacing: IslandStyle.buttonGap) {
            Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(tint).accessibilityHidden(true)
            Text(text).font(IslandStyle.small).foregroundStyle(IslandStyle.white(IslandStyle.primary))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            button()
        }
        .frame(minHeight: IslandStyle.controlHeight)
    }
}

/// Why there is no selected text to work with, in one line: only where the person could expect it.
struct IslandSelectionHint: View {
    let reading: SelectionDesk.Reading
    @ObservedObject var model: IslandSelection

    static func shows(_ reading: SelectionDesk.Reading, hidden: Bool) -> Bool {
        switch reading {
        case .nothing, .text: false
        case .needsAccess: !hidden
        case .refused, .secret, .tooLong, .asks: true
        }
    }

    var body: some View {
        switch reading {
        case .needsAccess:
            VStack(alignment: .leading, spacing: IslandStyle.buttonGap) {
                HStack(alignment: .top, spacing: 4) {
                    Text(T("To work on text you select in other apps, Pippa needs Accessibility. It lets her read and change text there.", table: "Island"))
                        .font(IslandStyle.small).foregroundStyle(IslandStyle.white(IslandStyle.secondary + 0.1))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    IslandDismissButton(help: T("Don’t offer this again", table: "Island")) { model.offerHidden = true }
                        .padding(.top, -4)
                }
                Button(T("Allow…", table: "Island")) { model.askForAccess() }.buttonStyle(IslandButtonStyle())
            }
        case .asks(let team):
            VStack(alignment: .leading, spacing: IslandStyle.buttonGap) {
                Text(T("Read selected text in %@?", table: "Island", model.appName))
                    .font(IslandStyle.title).foregroundStyle(IslandStyle.white(IslandStyle.primary))
                    .fixedSize(horizontal: false, vertical: true)
                Text(team != nil ? T("Pippa doesn’t know this app. She would read only what you select, when you press her shortcut. You can change this in Settings.", table: "Island")
                     : T("Pippa can’t tell who made this app, so she asks each time. She would read only what you have selected now.", table: "Island"))
                    .font(IslandStyle.small).foregroundStyle(IslandStyle.white(IslandStyle.secondary + 0.1))
                    .fixedSize(horizontal: false, vertical: true)
                IslandButtonRow {
                    Button(T("Don’t Read", table: "Island")) { model.mayRead(false) }.buttonStyle(IslandButtonStyle())
                    Button(T("Read", table: "Island")) { model.mayRead(true) }.buttonStyle(IslandButtonStyle(prominent: true))
                }
            }
        case .refused:
            caption("hand.raised", T("Pippa doesn’t read selected text in %@.", table: "Island", model.appName))
        case .secret:
            caption("lock", T("Pippa doesn’t read password fields.", table: "Island"))
        case .tooLong:
            caption("text.quote", T("The selected text is too long to work on here: %@ characters at most.", table: "Island", SelectionDesk.limit.formatted()))
        case .nothing, .text:
            EmptyView()
        }
    }

    private func caption(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: symbol).font(.system(size: 10, weight: .semibold)).accessibilityHidden(true)
            Text(text).font(IslandStyle.caption).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(IslandStyle.white(IslandStyle.secondary))
    }
}

/// In the conversation: the selected text a question went out with. Four lines, all of it after a click.
struct SelectedQuoteView: View {
    let quote: SelectedQuote
    private let expanded = State(initialValue: false)

    var body: some View {
        Button { expanded.wrappedValue.toggle() } label: {
            HStack(alignment: .top, spacing: Space.m) {
                Capsule().fill(Theme.fill3).frame(width: 2)
                VStack(alignment: .leading, spacing: Space.xxs) {
                    Text(T("Selected text from %@", table: "Island", quote.app)).font(Typo.caption).foregroundStyle(Theme.ink3)
                    Text(verbatim: quote.text.trimmingCharacters(in: .whitespacesAndNewlines))
                        .font(Typo.footnote).foregroundStyle(Theme.ink2)
                        .lineLimit(expanded.wrappedValue ? nil : 4).multilineTextAlignment(.leading)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(expanded.wrappedValue ? T("Show less", table: "Island") : T("Show all of it", table: "Island"))
        .accessibilityHint(expanded.wrappedValue ? T("Show less", table: "Island") : T("Show all of it", table: "Island"))
    }
}

/// Settings → Permissions, a row of a group: the apps the person was asked about, each with a switch. Folded while nobody
/// looks for them, gone while there are none.
struct SelectionAppsSettings: View {
    @ObservedObject private var model = IslandSelection.shared
    private let expandedState = State(initialValue: false)

    @ViewBuilder var body: some View {
        if !model.apps.isEmpty {
            SettingsDisclosure(symbol: "text.cursor", title: T("Selected text", table: "Settings"),
                               detail: T("Apps Pippa asked you about.", table: "Settings"), isExpanded: expandedState.projectedValue) {
                ForEach(model.apps) { app in
                    SettingsDivider()
                    SettingsRow(title: app.name.isEmpty ? app.bundleID : app.name) {
                        Toggle(T("Read selected text in %@", table: "Settings", app.name), isOn: Binding { app.reads } set: { model.setReads($0, in: app.signed, name: app.name) })
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                }
                SettingsNote(T("In common apps such as Mail, Notes and Word she reads selected text without asking; in password managers, terminals and remote desktops never.", table: "Settings"))
                    .padding(.bottom, Space.ml)
            }
            SettingsDivider()
        }
    }
}
