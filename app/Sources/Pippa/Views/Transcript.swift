import PippaCore
import SwiftUI

/// The conversation: questions and answers in one reading column, Pi's open questions under the running answer, and
/// the composer floating at the bottom.
struct Transcript: View {
    @ObservedObject var chat: ChatModel
    @ObservedObject var setup: SetupModel
    var conversation: Conversation
    @ObservedObject private var approvals = Approvals.shared
    /// The end of the conversation is in view: new words keep it there. Scrolled up, they don't pull the person down.
    private let atBottomState = State(initialValue: true)
    /// Until then the conversation just opened settles at its end.
    private let openingUntilState = State(initialValue: Date.distantPast)
    /// The person is scrolling (wheel, trackpad, scroll bar); only then may "at the bottom" turn off. Content growing
    /// under a programmatic scroll never does.
    private let userScrollingState = State(initialValue: false)
    /// Messages before this one were on screen already; later ones arrive with a little motion.
    private let settledState = State(initialValue: Settled(id: "", count: 0))

    private struct Settled: Equatable {
        var id: String
        var count: Int
    }

    /// The message a search opened, tinted for a moment.
    private let shownPassageState = State<UUID?>(initialValue: nil)

    /// Goes to the passage a search opened, once more after the first layout, and marks its message for a moment.
    private func showPassage(_ proxy: ScrollViewProxy) {
        guard let target = chat.passage, target.conversation == conversation.id else { return }
        chat.passage = nil
        atBottomState.wrappedValue = false
        openingUntilState.wrappedValue = .distantPast
        shownPassageState.wrappedValue = target.message
        let place = UnitPoint(x: 0.5, y: target.position)
        proxy.scrollTo(target.message, anchor: place)
        Task { @MainActor in
            for wait in [0, 80, 200] {
                try? await Task.sleep(for: .milliseconds(wait))
                if !userScrollingState.wrappedValue { proxy.scrollTo(target.message, anchor: place) }
            }
            try? await Task.sleep(for: .seconds(1.6))
            withAnimation(Theme.Curve.fade) { shownPassageState.wrappedValue = nil }
        }
    }

    /// What may move the end of the conversation while an answer comes in: cheap to compare on every new word,
    /// unlike the whole message.
    private struct Progress: Equatable {
        var text = 0, thinking = 0, steps = 0, cards = 0, receipts = 0, answeredQuestions = 0
        var failed = false
    }

    private var answeringHere: Bool { chat.isAnswering && chat.answeringID == conversation.id }

    private var progress: Progress {
        guard let last = conversation.messages.last else { return Progress() }
        return Progress(text: last.text.utf8.count, thinking: last.thinking?.utf8.count ?? 0, steps: last.steps.count,
                        cards: last.cards.count, receipts: last.receipts.count,
                        answeredQuestions: last.answeredQuestions?.count ?? 0, failed: last.error != nil)
    }

    private func errorFallback(for message: ChatMessage, isLast: Bool) -> MessageView.ErrorFallback? {
        guard isLast, let error = message.error, message.destination != nil,
              SettingsModel.shared.inferenceSettings.usesOnlineAI else { return nil }
        if error == ChatModel.limitMessage(.signedOut) { return .openSettings }
        if setup.isReady { return .useLocal }
        if error == ChatModel.limitMessage(.quota) { return .openSettings }
        return nil
    }

    private var showsCompactSetupStrip: Bool { setup.needsAttention && !setup.canAnswer }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    let settled = settledState.wrappedValue
                    ForEach(Array(conversation.messages.enumerated()), id: \.element.id) { index, message in
                        let last = index == conversation.messages.count - 1
                        let arrives = settled.id == conversation.id && index >= settled.count
                        MessageView(chat: chat, message: message, live: answeringHere && last, isLast: last,
                                    starting: answeringHere && last && chat.startingAI,
                                    writing: answeringHere && last && chat.isWriting,
                                    answering: chat.isAnswering, started: answeringHere && last ? chat.answerStarted : nil,
                                    waiting: answeringHere && last ? chat.retryWait.map(ChatModel.retryLabel) : nil,
                                    resumes: last && chat.offersResume(message),
                                    fallback: errorFallback(for: message, isLast: last),
                                    undoing: chat.undoing)
                            .equatable()
                            .arrives(arrives, delay: message.role == .assistant ? Theme.stagger : 0)
                            .background { if shownPassageState.wrappedValue == message.id { PassageMark() } }
                            .padding(.top, index == 0 ? 0 : message.role == .assistant ? 12 : 28)
                            .id(message.id)
                    }
                    // Pi's questions wait right under the answer that asked; from another conversation they show here
                    // too, so a question is never hidden.
                    ForEach(Array(approvals.questions.enumerated()), id: \.element.id) { index, question in
                        QuestionCard(question: question, handlesKeys: index == 0)
                            .padding(.top, Space.l)
                            .arrives(true)
                    }
                    // The end the chat follows (scrolled to its bottom): its height is the room above the composer, so a
                    // streaming answer never runs into it. Padding below this marker would stay hidden under the composer.
                    Color.clear.frame(height: Space.x3).id("end")
                }
                .padding(.top, Space.xxl).padding(.bottom, Space.l)
                .frame(maxWidth: Layout.column, alignment: .leading)
                .padding(.horizontal, Layout.gutter)
                .frame(maxWidth: .infinity)
            }
            // No scroll bar: `.hidden` still shows the wide one whenever a mouse is connected, `.never` does not.
            .scrollIndicators(.never)
            // Open at the end of the conversation, not at its top and then a jump.
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .onScrollPhaseChange { _, phase in
                userScrollingState.wrappedValue = phase == .interacting || phase == .tracking || phase == .decelerating
            }
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.visibleRect.maxY >= geometry.contentSize.height - 48
            } action: { _, atBottom in
                if atBottom { atBottomState.wrappedValue = true }
                else if userScrollingState.wrappedValue { atBottomState.wrappedValue = false }
            }
            // A conversation that was just opened is still being laid out (lazy rows, a font that loads late): for
            // that moment a change of its height goes to the end again. Without this the first conversation opened
            // sometimes stood at its top. Later height changes (steps opened by hand) leave the place alone.
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height } action: { _, _ in
                if Date() < openingUntilState.wrappedValue, !userScrollingState.wrappedValue { proxy.scrollTo("end", anchor: .bottom) }
            }
            .onAppear {
                // Opened mid-answer (or the first question just went out): the question and the answer still arrive.
                settledState.wrappedValue = Settled(id: conversation.id,
                                                    count: answeringHere ? max(0, conversation.messages.count - 2) : conversation.messages.count)
                // Pippa Island shows a new question without taking the keyboard from the app in front; only without
                // the island does the chat come forward for it.
                Approvals.shared.present("chat", reveal: { if !Island.shared.isShown { ChatWindow.shared.show() } })
                openingUntilState.wrappedValue = Date().addingTimeInterval(1)
                proxy.scrollTo("end", anchor: .bottom)
                // Once more after the first layout: lazy rows only know their real height then.
                Task { @MainActor in if atBottomState.wrappedValue { proxy.scrollTo("end", anchor: .bottom) } }
                showPassage(proxy)
            }
            // After what opening the conversation itself scrolls (`conversation.id` below).
            .onChange(of: chat.passage) { _, _ in Task { @MainActor in showPassage(proxy) } }
            .onDisappear { Approvals.shared.dismiss("chat") }
            .onChange(of: conversation.id) { _, id in
                settledState.wrappedValue = Settled(id: id, count: conversation.messages.count)
                atBottomState.wrappedValue = true
                openingUntilState.wrappedValue = Date().addingTimeInterval(1)
                proxy.scrollTo("end", anchor: .bottom)
            }
            .onChange(of: answeringHere) { _, answering in
                if !answering { settledState.wrappedValue = Settled(id: conversation.id, count: conversation.messages.count) }
            }
            // A new question or one from Pi: always to the end, also from further up.
            .onChange(of: conversation.messages.count + approvals.questions.count) { old, new in
                guard new > old else { return }
                atBottomState.wrappedValue = true
                withAnimation(Theme.arrive) { proxy.scrollTo("end", anchor: .bottom) }
            }
            // Words, steps and cards coming in: follow only while the end is in view.
            .onChange(of: progress) { _, _ in
                if atBottomState.wrappedValue { proxy.scrollTo("end", anchor: .bottom) }
            }
            .overlay(alignment: .bottom) {
                if !atBottomState.wrappedValue {
                    JumpToLatest(answering: answeringHere) {
                        atBottomState.wrappedValue = true
                        withAnimation(Theme.arrive) { proxy.scrollTo("end", anchor: .bottom) }
                    }
                    .padding(.bottom, Space.ml)
                    .transition(Theme.reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.85, anchor: .bottom)))
                }
            }
            // Arrives softly when scrolled up, leaves quickly back at the end.
            .animation(atBottomState.wrappedValue ? Theme.leave : Theme.arrive, value: atBottomState.wrappedValue)
            .overlay(alignment: .top) { if !showsCompactSetupStrip { BarFade() } }
            .safeAreaInset(edge: .top, spacing: 0) {
                if showsCompactSetupStrip {
                    CompactSetupStrip(setup: setup) { chat.newConversation() }
                        .transition(.opacity)
                }
            }
            .softBottomEdge()
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if setup.canAnswer {
                    Composer(chat: chat, setup: setup).floatingBar()
                }
            }
            .animation(Theme.arrive, value: showsCompactSetupStrip)
            .animation(Theme.arrive, value: setup.canAnswer)
        }
    }
}

/// Behind the message a search opened: a quiet tint that goes away by itself.
private struct PassageMark: View {
    var body: some View {
        RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(Theme.accentTint).padding(-Space.m)
            .transition(.opacity).accessibilityHidden(true)
    }
}

/// Compact pinned status strip while Pippa's AI is downloading or still needs setup (e.g. after running One PDF).
private struct CompactSetupStrip: View {
    @ObservedObject var setup: SetupModel
    var openSetup: () -> Void

    var body: some View {
        HStack(spacing: Space.ml) {
            switch setup.state {
            case .downloading(let progress, let remaining):
                let locale = Locale(identifier: Bundle.module.preferredLocalizations.first ?? "en")
                if setup.isWaitingForNetwork {
                    Image(systemName: "wifi.exclamationmark")
                        .font(Typo.callout.weight(.medium))
                        .foregroundStyle(Theme.need)
                        .accessibilityHidden(true)
                    Text(T("Waiting for internet…", table: "App"))
                        .font(Typo.footnote.weight(.medium))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                } else {
                    ProgressView().controlSize(.mini)
                    Text(T("Downloading Pippa’s AI", table: "App"))
                        .font(Typo.footnote.weight(.medium))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    GeometryReader { geometry in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Theme.fill2)
                            Capsule().fill(Theme.accent)
                                .frame(width: max(4, geometry.size.width * min(1, max(0, progress))))
                                .animation(Theme.arrive, value: progress)
                        }
                    }
                    .frame(width: 84, height: 5)
                    Text(progress, format: .percent.precision(.fractionLength(0)).locale(locale))
                        .font(Typo.figure)
                        .foregroundStyle(Theme.ink2)
                        .contentTransition(.numericText())
                    if let remaining {
                        Text(remaining < 60
                             ? T("Less than a minute left", table: "App")
                             : T("About %@ left", table: "App", Self.formatRemaining(remaining)))
                            .font(Typo.caption)
                            .foregroundStyle(Theme.ink3)
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: Space.s)
                ActionPill(title: T("Use an Online AI…", table: "App")) { setup.showsOnlineSetup = true }
            case .failed(let problem):
                Image(systemName: "exclamationmark.triangle")
                    .font(Typo.callout.weight(.medium))
                    .foregroundStyle(Theme.need)
                    .accessibilityHidden(true)
                Text(problem.message)
                    .font(Typo.footnote)
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                Spacer(minLength: Space.s)
                if problem.isOutOfSpace {
                    ActionPill(title: T("Check Again", table: "App")) { setup.begin() }
                } else if problem.canRetry {
                    ActionPill(title: T("Try Again", table: "App")) { setup.retry() }
                }
                ActionPill(title: T("Use an Online AI…", table: "App"), primary: !problem.canRetry && !problem.isOutOfSpace) {
                    setup.showsOnlineSetup = true
                }
            default:
                Image(systemName: "sparkles")
                    .font(Typo.callout.weight(.medium))
                    .foregroundStyle(Theme.accent)
                    .accessibilityHidden(true)
                Text(T("Finish setting up Pippa’s AI to chat.", table: "App"))
                    .font(Typo.footnote)
                    .foregroundStyle(Theme.ink2)
                    .lineLimit(1)
                Spacer(minLength: Space.s)
                ActionPill(title: T("Set up", table: "App"), primary: true, action: openSetup)
            }
        }
        .padding(.horizontal, Layout.gutter)
        .padding(.vertical, Space.m)
        .frame(maxWidth: Layout.column)
        .frame(maxWidth: .infinity)
        .background { Rectangle().fill(.bar).overlay(Color(nsColor: Theme.chatTint).opacity(0.6)) }
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.hairline).frame(height: 1) }
    }

    private static func formatRemaining(_ seconds: TimeInterval) -> String {
        let formatter = DateComponentsFormatter()
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: Bundle.module.preferredLocalizations.first ?? "en")
        formatter.calendar = calendar
        formatter.unitsStyle = .short
        formatter.allowedUnits = seconds < 60 ? [.second] : seconds >= 3600 ? [.hour, .minute] : [.minute]
        return formatter.string(from: seconds) ?? ""
    }
}

private extension View {
    /// The conversation scrolls on under the glass composer and softly fades out behind it; in snapshots the composer
    /// sits on the chat's own colour.
    @ViewBuilder func softBottomEdge() -> some View {
        if Theme.drawsGlass { scrollEdgeEffectStyle(.soft, for: .bottom) } else { self }
    }

    @ViewBuilder func floatingBar() -> some View {
        if Theme.drawsGlass { self } else { background(Color(nsColor: Theme.chatTint)) }
    }
}

/// The window's bar is transparent (one calm surface): words scrolled up would run into the title. They fade out under
/// it into the chat's own colour instead.
private struct BarFade: View {
    var body: some View {
        GeometryReader { geometry in
            let bar = geometry.safeAreaInsets.top, solid = bar + Space.s, fade = Space.xxl
            let tint = Color(nsColor: Theme.chatTint)
            LinearGradient(stops: [.init(color: tint, location: 0), .init(color: tint, location: solid / max(1, solid + fade)),
                                   .init(color: tint.opacity(0), location: 1)], startPoint: .top, endPoint: .bottom)
                .frame(width: geometry.size.width, height: solid + fade)
                .offset(y: -bar)
        }
        .frame(height: Space.s + Space.xxl)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Scrolled up: a small round glass button back to the end; while an answer comes in it says so.
private struct JumpToLatest: View {
    var answering: Bool
    var action: () -> Void
    private let hoverState = State(initialValue: false)

    var body: some View {
        Button(action: action) {
            HStack(spacing: Space.s) {
                if answering {
                    Text(T("New answer", table: "App")).font(Typo.footnote.weight(.medium))
                        .transition(.opacity.combined(with: .move(edge: .trailing)))
                }
                Image(systemName: "arrow.down").font(Typo.footnote.weight(.semibold))
            }
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, answering ? 14 : 0)
            .frame(minWidth: 32, minHeight: 32)
            .glass(16, interactive: true, lifted: hoverState.wrappedValue || answering)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering in withAnimation(Theme.quick) { hoverState.wrappedValue = hovering } }
        .animation(Theme.arrive, value: answering)
        .help(T("Jump to the latest", table: "App"))
        .accessibilityLabel(answering ? T("New answer", table: "App") : T("Jump to the latest", table: "App"))
    }
}
