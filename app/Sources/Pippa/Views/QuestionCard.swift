import PiRPC
import SwiftUI

/// A question Pi asks during an answer ("May Pippa search the web?"), right in the conversation instead of a window
/// (`Approvals`): what she wants to do, the exact details below, and the answers. Nothing is pre-selected, so Return
/// never allows by accident; Escape says no or cancels, once the answers have been in sight for a moment.
struct QuestionCard: View {
    var question: Approvals.Question
    /// Only the oldest open question takes Escape and Return.
    var handlesKeys: Bool
    private let textState: State<String>
    private let rememberState = State(initialValue: false)
    private let inSightState = State(initialValue: false)
    private let takesEscapeState = State(initialValue: false)
    @FocusState private var fieldFocused: Bool

    /// A task's question (TasksView): its answer goes to the task, and it stays open until there is one, so nothing cancels it.
    private let onAnswer: ((PiUIResponse) -> Void)?

    init(question: Approvals.Question, handlesKeys: Bool, onAnswer: ((PiUIResponse) -> Void)? = nil) {
        self.question = question
        self.onAnswer = onAnswer
        self.handlesKeys = handlesKeys
        textState = State(initialValue: question.request.prefill ?? "")
    }

    private var request: PiUIRequest { question.request }
    /// Escape says no or cancels, on the oldest question only.
    private var escape: KeyboardShortcut? { takesEscapeState.wrappedValue ? .cancelAction : nil }
    private var isPermissionGate: Bool { request.method == "confirm" }

    private var text: ApprovalPresentation { ApprovalPresentation.parse(request) }
    private var parsedChoices: ApprovalChoices { ApprovalChoices.parse(request.options) }
    private var validatedText: String? { ApprovalChoices.validatedText(textState.wrappedValue) }
    private var canSubmitInput: Bool { validatedText != nil }

    var body: some View {
        let text = self.text
        VStack(alignment: .leading, spacing: Space.l) {
            HStack(alignment: .firstTextBaseline, spacing: Space.m) {
                Image(systemName: isPermissionGate ? "hand.raised.fill" : request.method == "password" ? "lock.fill" : "questionmark.circle")
                    .font(Typo.caption.weight(.semibold))
                    .foregroundStyle(isPermissionGate ? Theme.need : Theme.accent)
                    .frame(width: 24, height: 24)
                    .background(isPermissionGate ? Theme.needTint : Theme.accentTint,
                                in: RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
                    .accessibilityHidden(true)
                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
                Text(text.title).font(Typo.headline).foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
            }
            if let first = text.summary {
                Text(ApprovalPresentation.formatted(first, baseFont: Typo.callout, valueFont: Typo.callout.weight(.semibold),
                                                    labelColor: Theme.ink2, valueColor: Theme.ink))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            // What exactly would happen (the search words, the address): right on the card, selectable to check.
            if let detail = text.detail {
                ReadToEnd(maxHeight: Self.detailHeight, surface: Theme.chatCard, arrow: Theme.ink2) {
                    Text(ApprovalPresentation.formatted(detail, baseFont: Typo.callout, valueFont: Typo.callout.weight(.semibold),
                                                        labelColor: Theme.ink2, valueColor: Theme.ink))
                        .lineSpacing(2)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let command = text.command {
                ReadToEnd(maxHeight: Self.detailHeight, surface: Theme.chatCard, arrow: Theme.ink2) {
                    CommandFold(command: command, ink: Theme.ink2, quiet: Theme.ink3)
                }
            }
            answers
                .onScrollVisibilityChange(threshold: 0.9) { inSightState.wrappedValue = $0 }
        }
        .task(id: handlesKeys && inSightState.wrappedValue) {
            takesEscapeState.wrappedValue = false
            guard handlesKeys, inSightState.wrappedValue else { return }
            // An Escape on its way when the question came was meant for something else.
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { takesEscapeState.wrappedValue = true }
        }
        .padding(Space.card)
        .frame(maxWidth: Layout.cardMax, alignment: .leading)
        .raised(Radius.card)
        .accessibilityElement(children: .contain)
    }

    static let detailHeight: CGFloat = 280

    @ViewBuilder private var answers: some View {
        switch request.method {
        case "confirm":
            ConfirmAnswers(request: request, escape: escape, answer: answer)
        case "select":
            let choices = parsedChoices
            VStack(alignment: .leading, spacing: Space.m) {
                VStack(alignment: .leading, spacing: Space.xs) {
                    ForEach(choices.options, id: \.self) { option in
                        SelectOptionRow(title: option) {
                            answer(.value(option))
                        }
                    }
                }
                if choices.allowsCustomText {
                    let active = fieldFocused || canSubmitInput
                    HStack(spacing: Space.s) {
                        ZStack(alignment: .leading) {
                            if textState.wrappedValue.isEmpty {
                                Text(T("Or type your own answer…", table: "Views"))
                                    .font(Typo.callout)
                                    .foregroundStyle(Theme.ink3)
                                    .allowsHitTesting(false)
                            }
                            TextField("", text: textState.projectedValue, axis: .horizontal)
                                .textFieldStyle(.plain).font(Typo.callout).foregroundStyle(Theme.ink)
                                .lineLimit(1...1)
                                .focused($fieldFocused)
                                .onSubmit { submitInput() }
                                .accessibilityLabel(T("Or type your own answer…", table: "Views"))
                        }
                        .padding(.horizontal, Space.ml).padding(.vertical, Space.m)
                        .background(Theme.chatInset, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                                .strokeBorder(active ? Theme.accent.opacity(0.55) : Theme.hairline, lineWidth: 1)
                        }
                        ActionPill(title: T("Send", table: "App"), primary: true) {
                            submitInput()
                        }
                        .disabled(!canSubmitInput)
                    }
                }
                if onAnswer == nil {
                    HStack(spacing: Space.m) {
                        Spacer(minLength: 0)
                        ActionPill(title: T("Cancel", table: "App"), shortcut: escape) { answer(.cancelled) }
                    }
                }
            }
        case "password":
            VStack(alignment: .leading, spacing: Space.l) {
                SecureField(text: textState.projectedValue, prompt: request.placeholder.map { Text($0).foregroundStyle(Theme.ink3) }) { EmptyView() }
                    .textFieldStyle(.plain).font(Typo.body)
                    .focused($fieldFocused)
                    .onSubmit { submitPassword() }
                    .accessibilityLabel(text.title)
                    .padding(.horizontal, Space.ml).padding(.vertical, Space.m)
                    .background(Theme.chatInset, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                            .strokeBorder(fieldFocused ? Theme.accent.opacity(0.55) : Theme.hairline, lineWidth: 1)
                    }
                    .task(id: handlesKeys) { await takeKeyboard() }
                HStack(spacing: Space.m) {
                    Toggle(T("Remember in Keychain", table: "App"), isOn: rememberState.projectedValue)
                        .toggleStyle(.checkbox).font(Typo.callout)
                    Spacer(minLength: 0)
                    ActionPill(title: T("Cancel", table: "App"), shortcut: escape) { answer(.cancelled) }
                    ActionPill(title: T("Open", table: "App"), primary: true) { submitPassword() }
                        .disabled(textState.wrappedValue.isEmpty)
                }
            }
        default:
            VStack(alignment: .trailing, spacing: Space.m) {
                TextField(text: textState.projectedValue, prompt: request.placeholder.map { Text($0) },
                          axis: request.method == "editor" ? .vertical : .horizontal) { EmptyView() }
                    .textFieldStyle(.plain).font(Typo.body)
                    .lineLimit(request.method == "editor" ? 3...10 : 1...1)
                    .focused($fieldFocused)
                    .onSubmit { submitInput() }
                    .padding(.horizontal, Space.ml).padding(.vertical, Space.m)
                    .background(Theme.chatInset, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: Radius.control, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1) }
                    .task(id: handlesKeys) { await takeKeyboard() }
                HStack(spacing: Space.m) {
                    if onAnswer == nil { ActionPill(title: T("Cancel", table: "App"), shortcut: escape) { answer(.cancelled) } }
                    ActionPill(title: T("OK", table: "App"), primary: true) { submitInput() }
                        .disabled(!canSubmitInput)
                }
            }
        }
    }

    /// The field gets the keyboard once it is free, now or later: from the empty question field, so a password is not typed
    /// into the chat, but never from under the person's hands. A search word with Return would be the answer otherwise.
    private func takeKeyboard() async {
        while handlesKeys, !fieldFocused {
            // After the question field's own focus when both appear.
            try? await Task.sleep(for: .milliseconds(200))
            if Task.isCancelled { return }
            if FreeKeyboard.isFree() { fieldFocused = true; return }
        }
    }

    /// As typed: spaces can be part of a password.
    private func submitPassword() {
        guard !textState.wrappedValue.isEmpty else { return }
        answer(.secret(textState.wrappedValue, remember: rememberState.wrappedValue))
    }

    private func submitInput() {
        guard let value = validatedText else { return }
        answer(.value(value))
    }

    private func answer(_ response: PiUIResponse) {
        if let onAnswer { return onAnswer(response) }
        withAnimation(Theme.leave) { Approvals.shared.answer(question.id, response) }
    }
}

/// One full-width 1-click option row inside `QuestionCard`.
private struct SelectOptionRow: View {
    var title: String
    var action: () -> Void
    private let hoverState = State(initialValue: false)

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
        Button(action: action) {
            HStack(alignment: .center, spacing: Space.m) {
                Text(title)
                    .font(Typo.callout)
                    .foregroundStyle(Theme.ink)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right")
                    .font(Typo.caption.weight(.semibold))
                    .foregroundStyle(hoverState.wrappedValue ? Theme.accent : Theme.ink3)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, Space.ml)
            .padding(.vertical, Space.m)
            .background(hoverState.wrappedValue ? Theme.accentTint : Theme.fill, in: shape)
            .overlay {
                shape.strokeBorder(hoverState.wrappedValue ? Theme.accent.opacity(0.35) : Theme.hairline, lineWidth: 1)
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovering in withAnimation(Theme.quick) { hoverState.wrappedValue = hovering } }
        .accessibilityLabel(title)
    }
}

/// A compact, dimmed read-only record of a question Pi asked and how the person answered or cancelled it.
struct AnsweredQuestionRow: View {
    var item: AnsweredQuestion

    private var symbol: String {
        switch item.outcome {
        case .allowed, .answered: "checkmark.circle"
        case .declined: "xmark.circle"
        case .cancelled: "minus.circle"
        }
    }

    private var symbolColor: Color {
        switch item.outcome {
        case .allowed, .answered: Theme.ok.opacity(0.8)
        case .declined, .cancelled: Theme.ink3
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
        HStack(alignment: .firstTextBaseline, spacing: Space.m) {
            Image(systemName: symbol)
                .font(Typo.footnote.weight(.medium))
                .foregroundStyle(symbolColor)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Space.xxs) {
                Text(item.title)
                    .font(Typo.footnote.weight(.medium))
                    .foregroundStyle(Theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail = item.detail, !detail.isEmpty {
                    Text(detail)
                        .font(Typo.caption)
                        .foregroundStyle(Theme.ink3)
                        .lineLimit(2)
                        .truncationMode(.tail)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(item.displayAnswer)
                .font(Typo.caption.weight(.medium))
                .foregroundStyle(item.outcome == .cancelled || item.outcome == .declined ? Theme.ink3 : Theme.ink2)
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, Space.m)
                .padding(.vertical, Space.xxs)
                .background(Theme.fill2, in: Capsule())
        }
        .padding(.horizontal, Space.card)
        .padding(.vertical, Space.ml)
        .frame(maxWidth: Layout.cardMax, alignment: .leading)
        .background(Theme.fill, in: shape)
        .overlay {
            shape.strokeBorder(Theme.hairline, lineWidth: 1)
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.title): \(item.displayAnswer)")
    }
}
