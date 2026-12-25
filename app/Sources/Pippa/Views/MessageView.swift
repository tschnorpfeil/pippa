import AppKit
import PippaCore
import SwiftUI

/// One question (a bubble on the right, its files above it) or one answer (what Pippa did, the text, cards, what she
/// changed, and Copy and Ask Again). It reads the chat only through its inputs, so a new word in the running answer
/// redraws that answer and not every message before it.
struct MessageView: View, Equatable {
    let chat: ChatModel
    var message: ChatMessage
    /// The answer that is coming in right now.
    var live: Bool
    var isLast: Bool
    /// The AI on this Mac is still starting for this answer.
    var starting = false
    /// Words of this answer are coming in right now.
    var writing = false
    /// An answer runs somewhere: Edit and Ask Again wait.
    var answering: Bool
    var started: Date?
    /// Pi waits before it tries the online AI again: what the row says instead (`ChatModel.retryLabel`).
    var waiting: String?
    /// A question of this answer is open: she waits for the person.
    var asks = false
    /// The running answer keeps room for the words to come (`MarkdownText.reserves`).
    var reserves = true
    /// The answer stopped at the online AI's limit and typed words still go to its session (`ChatModel.offersResume`).
    var resumes = false
    /// Quick recovery action beside Try Again when an online answer fails.
    var fallback: ErrorFallback? = nil
    var undoing: Set<String>
    /// Offered under the latest answer.
    var nextSteps: [NextStep] = []
    /// This answer is being read aloud.
    var reading = false

    enum ErrorFallback: Equatable { case useLocal, openSettings }
    private let hoverState = State(initialValue: false)
    /// Not part of `==`: the action is the same for every message.
    @Environment(\.openRoutineEditor) private var openRoutineEditor
    /// Cards, receipts and an error already there when the answer came on screen; ones that come later arrive.
    private let seenState = State<(cards: Int, receipts: Int, error: Bool)?>(initialValue: nil)

    private var hover: Bool { hoverState.wrappedValue }

    nonisolated static func == (a: MessageView, b: MessageView) -> Bool {
        a.message == b.message && a.live == b.live && a.isLast == b.isLast && a.starting == b.starting && a.writing == b.writing && a.answering == b.answering
            && a.started == b.started && a.waiting == b.waiting && a.asks == b.asks && a.reserves == b.reserves && a.resumes == b.resumes && a.fallback == b.fallback && a.undoing == b.undoing
            && a.nextSteps == b.nextSteps && a.reading == b.reading
    }

    var body: some View {
        Group {
            switch message.role {
            case .user: user
            case .assistant: assistant
            }
        }
        .onHover { hovering in withAnimation(Theme.quick) { hoverState.wrappedValue = hovering } }
        .onAppear { seenState.wrappedValue = (message.cards.count, message.receipts.count, message.error != nil) }
    }

    private var user: some View {
        VStack(alignment: .trailing, spacing: Space.s) {
            if !message.files.isEmpty {
                FlowRow(spacing: Space.s, maxItemWidth: 240, trailing: true) {
                    ForEach(message.files, id: \.self) { path in FileChip(url: URL(fileURLWithPath: path)) }
                }
                .padding(.leading, 64)
            }
            // Shared parts are named below the question already.
            if let along = message.along, message.shared == nil { SentContext(along: along) }
            HStack(alignment: .bottom, spacing: Space.xs) {
                // Quiet actions beside the bubble, shown on hover: no space taken below it.
                HStack(spacing: Space.xxs) {
                    if !message.text.isEmpty {
                        CopyButton(text: message.text, compact: true)
                        GhostButton(title: T("Make routine", table: "App"), symbol: "repeat", compact: true) {
                            openRoutineEditor(.fromText(message.text))
                        }
                    }
                    GhostButton(title: T("Edit", table: "App"), symbol: "pencil", compact: true) { chat.edit(message) }
                        .disabled(answering)
                }
                .opacity(hover ? 1 : 0)
                .allowsHitTesting(hover)
                if !message.text.isEmpty {
                    FractionalWidth(fraction: 0.78) {
                        Text(message.text)
                            .font(Typo.body).foregroundStyle(Theme.ink).lineSpacing(4)
                            .textSelection(.enabled)
                            .padding(.horizontal, 14).padding(.vertical, Space.ml)
                            .background(Theme.chatUser, in: RoundedRectangle(cornerRadius: Radius.bubble, style: .continuous))
                    }
                }
            }
            if let quote = message.selection { SelectedQuoteView(quote: quote).padding(.leading, 64) }
            // Where it went, said where it happened: "Sent to OpenAI · GPT-6.1 with Lease.pdf, Calendar, next 7 days".
            if let destination = message.destination {
                Label {
                    let shared = message.shared ?? []
                    Text(shared.isEmpty ? T("Sent to %@", table: "App", destination)
                         : T("Sent to %@ with %@", table: "App", destination, shared.formatted(ShareReviewSheet.appList)))
                } icon: { Image(systemName: "cloud") }
                .font(Typo.caption).foregroundStyle(Theme.ink3)
                .padding(.leading, 64)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var assistant: some View {
        let seen = seenState.wrappedValue
        return VStack(alignment: .leading, spacing: Space.l) {
            // Under the latest answer the row stays also when there was nothing to tell: it turns into the summary in its
            // place, and the words below do not move up.
            if live || !message.steps.isEmpty || !(message.thinking ?? "").isEmpty || message.stopped == true || isLast && message.duration != nil {
                WorkView(message: message, live: live, starting: starting, writing: writing, started: started, waiting: waiting, asks: asks)
            }
            if let answered = message.answeredQuestions, !answered.isEmpty {
                VStack(alignment: .leading, spacing: Space.s) {
                    ForEach(answered) { item in
                        AnsweredQuestionRow(item: item)
                    }
                }
            }
            // There from the start of the answer, so its first words find their place.
            if live || !message.text.isEmpty {
                MarkdownText(text: message.text, highlights: live ? [] : message.unsupportedDates ?? [], live: live, reserves: reserves,
                             words: live ? chat.liveWords(of: message.id) : nil, message: message.id)
                    .environment(\.answer, AnswerContext(chat: chat, message: message, live: live, undoing: undoing))
            }
            if !live, let dates = message.unsupportedDates, !dates.isEmpty { DateNote(dates: dates) }
            if !message.cards.isEmpty { ResultCardsView(cards: message.cards, arrivingFrom: seen?.cards).environment(\.fileCardChat, chat) }
            let coveredReceipts = ReceiptRow.coveredIndices(receipts: message.receipts, cards: message.cards)
            let visibleReceipts = Array(message.receipts.enumerated()).filter {
                !coveredReceipts.contains($0.offset)
            }
            if !visibleReceipts.isEmpty {
                VStack(alignment: .leading, spacing: Space.s) {
                    ForEach(visibleReceipts, id: \.offset) { index, receipt in
                        ReceiptRow(receipt: receipt, undoing: undoing.contains(ChatModel.undoKey(message.id, index)),
                                   undo: live ? nil : { chat.undo(receiptAt: index, in: message.id) })
                            .arrives(seen.map { index >= $0.receipts } ?? false,
                                     delay: Double(message.cards.count + index) * Theme.stagger)
                    }
                }
            }
            // One receipt for the whole answer when it changed more than one thing, something is unclear, nothing else
            // under the answer names the change (Pi's file changes), or it can undo more than the receipts above (`RunSummary.shows`).
            if !live, let run = message.run, run.shows(beside: message.receipts.filter { $0.turnID == nil || $0.turnID == run.run }),
               // One changed file whose card has its own Undo needs no second receipt.
               !(run.changes == 1 && run.unclear == 0 && message.cards.contains(where: \.offersUndo)) {
                RunReceiptRow(summary: run, undoing: undoing.contains(ChatModel.undoKey(message.id, -1)),
                              undo: { chat.undoRun(in: message.id) })
            }
            if !live, let kind = message.vaultOffer.flatMap(VaultKind.init(rawValue:)) {
                VaultOfferCard(kind: kind, open: { VaultPage.shared.offer(kind) }, dismiss: { chat.dismissVaultOffer(in: message.id) })
            }
            if let error = message.error {
                ErrorBox(text: error, retry: isLast && !answering ? { chat.retry() } : nil,
                         pauses: message.resumeAfter != nil,
                         resumeAfter: isLast && !answering && resumes ? message.resumeAfter : nil, resume: { chat.resume() },
                         fallback: isLast && !answering ? fallback : nil)
                    .arrives(seen.map { !$0.error } ?? false)
            }
            if !live { footer }
            if !live, isLast { NextStepChips(steps: nextSteps) { chat.take($0) } }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    /// What the answer read on the left, Copy and Ask Again on the right (always on the last answer, on hover else).
    @ViewBuilder private var footer: some View {
        let sources = message.sources ?? []
        let showsActions = hover || isLast || reading
        if !sources.isEmpty || !message.text.isEmpty {
            // Beside a wide panel the actions are symbols, so the sources keep their names.
            ViewThatFits(in: .horizontal) {
                footerRow(sources, showsActions: showsActions, compact: false)
                footerRow(sources, showsActions: showsActions, compact: true)
            }
            .padding(.top, -Space.xs)
        }
    }

    private func footerRow(_ sources: [ChatSource], showsActions: Bool, compact: Bool) -> some View {
        HStack(spacing: Space.m) {
            if let destination = message.destination {
                Label(T("Answer from %@", table: "App", destination), systemImage: "cloud")
                    .font(Typo.caption).foregroundStyle(Theme.ink3).lineLimit(1)
            }
            if !sources.isEmpty { SourceChips(sources: sources).frame(minWidth: 0, idealWidth: 180, maxWidth: .infinity, alignment: .leading) } else { Spacer(minLength: Space.m) }
            HStack(spacing: Space.xxs) {
                if !message.text.isEmpty {
                    GhostButton(title: reading ? T("Stop reading aloud", table: "Answers") : T("Read aloud", table: "Answers"),
                                symbol: reading ? "stop.fill" : "speaker.wave.2", compact: true) { chat.readAloud(message) }
                    CopyAnswerButton(markdown: message.text, compact: compact)
                    if message.error == nil { ArtifactExportButton(kind: .answer) { ArtifactExport(answer: message, title: chat.current?.title ?? "Pippa") } }
                }
                if isLast && message.error == nil {
                    GhostButton(title: T("Ask Again", table: "App"), symbol: "arrow.clockwise", compact: compact) { chat.retry() }
                        .disabled(answering)
                }
            }
            .opacity(showsActions ? 1 : 0)
            .allowsHitTesting(showsActions)
        }
    }
}

/// Proposes a share of the offered width to its one child and puts it at the trailing edge (the question bubble).
private struct FractionalWidth: SwiftUI.Layout {
    var fraction: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let width = proposal.width.map { $0 * fraction }
        return child.sizeThatFits(ProposedViewSize(width: width, height: nil))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let child = subviews.first else { return }
        let size = child.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
        child.place(at: CGPoint(x: bounds.maxX, y: bounds.minY), anchor: .topTrailing, proposal: ProposedViewSize(width: bounds.width, height: size.height))
    }
}

private struct ErrorBox: View {
    var text: String
    var retry: (() -> Void)?
    /// A short break of the online AI, not a failure.
    var pauses = false
    /// The online AI stayed at its limit: Continue instead of Try Again, counting down until it may go.
    var resumeAfter: Date?
    var resume: () -> Void = {}
    var fallback: MessageView.ErrorFallback? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.ml) {
            Image(systemName: pauses ? "hourglass" : "exclamationmark.triangle.fill").foregroundStyle(pauses ? Theme.need : Theme.bad)
                .accessibilityHidden(true)
            Text(text).font(Typo.callout).foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            Spacer(minLength: Space.m)
            HStack(spacing: Space.s) {
                if let fallback {
                    switch fallback {
                    case .useLocal:
                        ActionPill(title: T("Use this Mac", table: "Settings")) {
                            try? SettingsModel.shared.saveInferenceSettings(SettingsModel.shared.inferenceSettings.onThisMac())
                        }
                    case .openSettings:
                        ActionPill(title: T("Settings…", table: "App")) { SettingsWindow.shared.show(.ai) }
                    }
                }
                if let resumeAfter {
                    // Once a second until Continue may go, then no more ticks.
                    TimelineView(.explicit(ChatModel.resumeTicks(until: resumeAfter))) { context in
                        let left = Int(resumeAfter.timeIntervalSince(context.date).rounded(.up))
                        if left > 0 {
                            Text(T("Continue in %lld s", table: "App", left)).font(Typo.footnote.weight(.medium)).monospacedDigit()
                                .foregroundStyle(Theme.ink2).frame(height: 26)
                        } else { ActionPill(title: T("Continue", table: "App"), primary: true, action: resume) }
                    }
                } else if let retry { ActionPill(title: T("Try Again", table: "App"), action: retry) }
            }
            .fixedSize()
        }
        .padding(.horizontal, Space.card).padding(.vertical, Space.l)
        .frame(maxWidth: Layout.cardMax, alignment: .leading)
        .background(pauses ? Theme.needTint : Theme.badTint, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
    }
}

/// Dates in the answer that nothing Pippa read shows (`DateEvidence`): the model worked them out itself.
private struct DateNote: View {
    var dates: [String]

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.m) {
            Image(systemName: "calendar.badge.exclamationmark").foregroundStyle(Theme.need).accessibilityHidden(true)
            Text(T("Not in what I read: %@. I worked this out myself, so please check it.", table: "App",
                   dates.formatted(.list(type: .and))))
                .foregroundStyle(Theme.ink2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(Typo.footnote)
        .padding(.horizontal, Space.card).padding(.vertical, Space.m)
        .frame(maxWidth: Layout.cardMax, alignment: .leading)
        .background(Theme.needTint.opacity(0.6), in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
    }
}

/// A file the person added to a question; a click opens it.
private struct FileChip: View {
    var url: URL
    private let hoverState = State(initialValue: false)

    var body: some View {
        Button { NSWorkspace.shared.open(url) } label: {
            HStack(spacing: Space.s) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 16, height: 16)
                Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
            }
            .font(Typo.footnote).foregroundStyle(Theme.ink)
            .padding(.horizontal, Space.ml).frame(height: 30)
            .raised(Radius.control, lifted: hoverState.wrappedValue)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in withAnimation(Theme.quick) { hoverState.wrappedValue = hovering } }
        .help(url.path)
    }
}
