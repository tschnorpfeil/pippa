import PippaCore
import SwiftUI

/// The conversation: questions and answers in one reading column, Pi's open questions under the running answer, and
/// the composer floating at the bottom.
struct Transcript: View {
    @ObservedObject var chat: ChatModel
    @ObservedObject var setup: SetupModel
    var conversation: Conversation
    @ObservedObject private var approvals = Approvals.shared
    @ObservedObject private var readAloud = ReadAloud.shared
    /// The end is followed while it is in view; scrolled up, the place belongs to the reader (`ReadingPlace`).
    private let placeState = State(initialValue: Place())
    private let positionState = State(initialValue: ScrollPosition(edge: .bottom))
    /// Something is below the window and nothing brings it into view by itself.
    private let showsJumpState = State(initialValue: false)

    /// Changes with every movement and redraws nothing.
    @MainActor
    private final class Place {
        var reading = ReadingPlace()
        let glide = PageGlide()
        /// The person has the wheel, the trackpad or the scroll bar.
        var isScrolled = false
        /// Runs while a conversation just opened, or a new question, settles at its end.
        var settling: Task<Void, Never>?
        /// The page glides while it settles: something was added below what is being read.
        var settlesGliding = false
        /// The room a running answer has taken. It keeps it when it ends, until the next question: the words do not
        /// slide down because less room is needed, and cards and next steps find their place in it.
        var held: (message: UUID, height: CGFloat)?

        /// Whether it needs more room than before.
        func hold(_ message: UUID, _ height: CGFloat) -> Bool {
            if held?.message == message, height <= held?.height ?? 0 { return false }
            held = (message, height)
            return true
        }

        func endSettling() { settling?.cancel(); settling = nil }
    }

    /// The words after a question fill the room it had before more is reserved: what stands above stays where it is.
    private let fillsState = State(initialValue: false)
    /// The chat's width, for the button to the end.
    private let widthState = State<CGFloat>(initialValue: 0)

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
        let place = placeState.wrappedValue
        place.reading.leaveEnd()
        place.endSettling()
        shownPassageState.wrappedValue = target.message
        let anchor = UnitPoint(x: 0.5, y: target.position)
        proxy.scrollTo(target.message, anchor: anchor)
        Task { @MainActor in
            for wait in [0, 80, 200] {
                try? await Task.sleep(for: .milliseconds(wait))
                // Until the person scrolls themselves.
                if !place.isScrolled { proxy.scrollTo(target.message, anchor: anchor) }
            }
            try? await Task.sleep(for: .seconds(1.6))
            withAnimation(Theme.Curve.fade) { shownPassageState.wrappedValue = nil }
        }
    }

    /// What stands at the end. Not the number of messages: an edited or repeated question takes the place of others, so
    /// there may be fewer afterwards.
    private struct Newest: Equatable { var conversation: String, message: UUID?, questions: Int }

    private var answeringHere: Bool { chat.isAnswering && chat.answeringID == conversation.id }

    private func errorFallback(for message: ChatMessage, isLast: Bool) -> MessageView.ErrorFallback? {
        guard isLast, let error = message.error, message.destination != nil,
              SettingsModel.shared.inferenceSettings.usesOnlineAI else { return nil }
        if error == ChatModel.limitMessage(.signedOut) { return .openSettings }
        if setup.hasLocalAI { return .useLocal }
        if error == ChatModel.limitMessage(.quota) { return .openSettings }
        return nil
    }

    private var showsCompactSetupStrip: Bool { setup.needsAttention && !setup.canAnswer }

    var body: some View {
        let edit = answeringHere ? nil : chat.editScope
        ScrollViewReader { proxy in page(proxy, edit: edit) }
    }

    private func page(_ proxy: ScrollViewProxy, edit: ChatModel.EditScope?) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                let settled = settledState.wrappedValue
                ForEach(Array(conversation.messages.enumerated()), id: \.element.id) { index, message in
                    let last = index == conversation.messages.count - 1
                    let arrives = settled.id == conversation.id && index >= settled.count
                    VStack(alignment: .leading, spacing: 0) {
                        MessageView(chat: chat, message: message, live: answeringHere && last, isLast: last,
                                    starting: answeringHere && last && chat.startingAI,
                                    writing: answeringHere && last && chat.isWriting,
                                    answering: chat.isAnswering, started: answeringHere && last ? chat.answerStarted : nil,
                                    waiting: answeringHere && last ? chat.retryWait.map(ChatModel.retryLabel) : nil,
                                    asks: answeringHere && last && approvals.hasOpenQuestions(in: conversation.id),
                                    reserves: approvals.questions.isEmpty && !fillsState.wrappedValue,
                                    resumes: last && chat.offersResume(message),
                                    fallback: errorFallback(for: message, isLast: last),
                                    undoing: chat.undoing,
                                    nextSteps: last && !answeringHere ? chat.nextSteps(under: message.id) : [],
                                    reading: readAloud.message == message.id)
                            .equatable()
                            // What an edited question will replace steps back.
                            .opacity(edit.map { index >= $0.index } ?? false ? 0.45 : 1)
                            .arrives(arrives, delay: message.role == .assistant ? Theme.stagger : 0)
                            .background { if shownPassageState.wrappedValue == message.id { PassageMark() } }
                        // In the answer's own row: together they keep the room the answer had.
                        if last { questions }
                    }
                    .frame(minHeight: last && placeState.wrappedValue.held?.message == message.id ? placeState.wrappedValue.held?.height : nil, alignment: .top)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [placeState, fillsState] height in
                        if last, answeringHere, placeState.wrappedValue.hold(message.id, height), approvals.questions.isEmpty { fillsState.wrappedValue = false }
                    }
                    .padding(.top, index == 0 ? 0 : message.role == .assistant ? 12 : 28)
                    .id(message.id)
                }
                if conversation.messages.isEmpty { questions }
            }
            // The end the chat follows; below it is the room above the composer. Not a row of its own: a lazy stack
            // guesses the height of rows out of sight, and the page went too far down and back with every line.
            .padding(.top, Space.xxl).padding(.bottom, Space.x3)
            .background(alignment: .bottom) { PageGlide.Anchor(glide: placeState.wrappedValue.glide).frame(height: 1) }
            .frame(maxWidth: Layout.column, alignment: .leading)
            .padding(.horizontal, Layout.gutter)
            .frame(maxWidth: .infinity)
        }
        // No scroll bar: `.hidden` still shows the wide one whenever a mouse is connected, `.never` does not.
        .scrollIndicators(.never)
        // Open at the end of the conversation, not at its top and then a jump.
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .scrollPosition(positionState.projectedValue)
        .onScrollPhaseChange { _, phase in
            placeState.wrappedValue.isScrolled = phase == .interacting || phase == .tracking || phase == .decelerating
        }
        // The text above never moves for someone who scrolled up. At the end, a running answer moves on by the room it
        // reserves (`AnswerBodyView.reserve`), and a conversation just opened settles there.
        .onScrollGeometryChange(for: ReadingPlace.Geometry.self) { geometry in
            // The container is what the window's bar and the composer leave free.
            ReadingPlace.Geometry(content: geometry.contentSize.height,
                                  top: geometry.contentOffset.y + geometry.contentInsets.top,
                                  height: geometry.containerSize.height, width: geometry.containerSize.width)
        } action: { old, new in
            let place = placeState.wrappedValue
            if new.width != widthState.wrappedValue { widthState.wrappedValue = new.width }
            // Only the person moves up without anything having changed its size.
            if place.isScrolled || old.content == new.content, new.top < old.top - 0.5 { place.endSettling() }
            let settles = place.settling != nil
            if !settles { place.reading.moved(from: old, to: new, byPerson: place.isScrolled) }
            let brings = settles || answeringHere && place.reading.follows
            if brings, new.below > 0.5 {
                positionState.wrappedValue.scrollTo(edge: .bottom)
            } else if brings, !settles || place.settlesGliding, new.top > old.top + 1 {
                // The place has changed at once; the window server lets the page glide there.
                place.glide.start(new.top - old.top)
            }
            let jump = !brings && new.below > 48
            if jump != showsJumpState.wrappedValue { showsJumpState.wrappedValue = jump }
        }
        .onAppear {
            // Opened mid-answer (or the first question just went out): the question and the answer still arrive.
            settledState.wrappedValue = Settled(id: conversation.id,
                                                count: answeringHere ? max(0, conversation.messages.count - 2) : conversation.messages.count)
            // Pippa Island shows a new question without taking the keyboard from the app in front; only without
            // the island does the chat come forward for it.
            Approvals.shared.present("chat", reveal: { if !Island.shared.isShown { ChatWindow.shared.show() } })
            if chat.offeredSteps?.conversation != conversation.id { chat.offerNextSteps(in: conversation.id) }
            settle()
            positionState.wrappedValue.scrollTo(edge: .bottom)
            // Once more after the first layout: lazy rows only know their real height then.
            Task { @MainActor in if placeState.wrappedValue.reading.follows { positionState.wrappedValue.scrollTo(edge: .bottom) } }
            showPassage(proxy)
        }
        // After what opening the conversation itself scrolls (`conversation.id` below).
        .onChange(of: chat.passage) { _, _ in Task { @MainActor in showPassage(proxy) } }
        .onDisappear { Approvals.shared.dismiss("chat"); readAloud.stop() }
        .onChange(of: conversation.id) { _, id in
            readAloud.stop()
            settledState.wrappedValue = Settled(id: id, count: conversation.messages.count)
            chat.offerNextSteps(in: id)
            settle()
            positionState.wrappedValue.scrollTo(edge: .bottom)
        }
        .onChange(of: answeringHere) { _, answering in
            guard !answering else { return }
            settledState.wrappedValue = Settled(id: conversation.id, count: conversation.messages.count)
        }
        // A new question or one from Pi: always to the end, also from further up.
        .onChange(of: Newest(conversation: conversation.id, message: conversation.messages.last?.id, questions: approvals.questions.count)) { old, new in
            guard old.conversation == new.conversation, old.message != new.message || new.questions > old.questions else { return }
            readAloud.stop()
            if new.questions > old.questions { fillsState.wrappedValue = true }
            settle(gliding: true)
            withAnimation(Theme.arrive) { positionState.wrappedValue.scrollTo(edge: .bottom) }
        }
        .overlay(alignment: .bottom) {
            if jumpsBeside {
                Color.clear.frame(maxWidth: Layout.column, maxHeight: 0)
                    .overlay(alignment: .bottomTrailing) { jump.padding(.bottom, Space.m).alignmentGuide(.trailing) { $0[.leading] - Space.xl } }
            }
        }
        .overlay(alignment: .top) { if !showsCompactSetupStrip { BarFade() } }
        .safeAreaInset(edge: .top, spacing: 0) {
            if showsCompactSetupStrip {
                CompactSetupStrip(setup: setup) { chat.newConversation() }
                    .transition(.opacity)
            }
        }
        .composerBar {
            VStack(spacing: 0) {
                if !jumpsBeside {
                    jump.frame(maxWidth: Layout.column, alignment: .trailing).padding(.horizontal, Layout.gutter)
                        .padding(.vertical, showsJumpState.wrappedValue ? Space.s : 0)
                }
                if setup.canAnswer {
                    if let edit { EditNotice(scope: edit) { chat.cancelEdit() }.transition(.opacity) }
                    Composer(chat: chat, setup: setup)
                }
            }
            .floatingBar()
            .animation(edit == nil ? Theme.leave : Theme.arrive, value: edit)
        }
        .animation(Theme.arrive, value: showsCompactSetupStrip)
        .animation(Theme.arrive, value: setup.canAnswer)
    }

    /// Pi's questions wait right under the answer that asked; from another conversation they show here too, so a question
    /// is never hidden.
    private var questions: some View {
        ForEach(Array(approvals.questions.enumerated()), id: \.element.id) { index, question in
            QuestionCard(question: question, handlesKeys: index == 0)
                .padding(.top, Space.l)
                .arrives(true)
        }
    }

    private var jumpWords: String? {
        approvals.questions.isEmpty ? answeringHere ? T("New answer", table: "App") : nil : T("Pippa has a question", table: "Island")
    }

    /// Beside the column where there is room for its words, else in a row of its own above the composer: over the
    /// conversation it lay on values and buttons.
    private var jumpsBeside: Bool {
        (widthState.wrappedValue - Layout.column) / 2 >= JumpToLatest.width(jumpWords) + Space.xl + Space.m
    }

    /// "To the end".
    private var jump: some View {
        ZStack {
            if showsJumpState.wrappedValue {
                JumpToLatest(words: jumpWords) {
                    placeState.wrappedValue.reading.toEnd()
                    withAnimation(Theme.arrive) { positionState.wrappedValue.scrollTo(edge: .bottom) }
                }
                .transition(Theme.reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.85)))
            }
        }
        // Arrives softly when scrolled up, leaves quickly back at the end.
        .animation(showsJumpState.wrappedValue ? Theme.arrive : Theme.leave, value: showsJumpState.wrappedValue)
    }

    /// The end comes into view and stays there for a moment, whatever is still being laid out (lazy rows, cards).
    private func settle(gliding: Bool = false) {
        let place = placeState.wrappedValue
        place.reading.toEnd()
        place.settlesGliding = gliding
        place.endSettling()
        // A second in ten turns: on a busy Mac the first layout alone took longer than one by the clock, and the
        // conversation stayed further up.
        place.settling = Task { [weak place] in
            for _ in 0..<10 { try? await Task.sleep(for: .milliseconds(100)) }
            if !Task.isCancelled { place?.settling = nil }
        }
    }
}

/// Moves the page on under a running answer. The scroll position jumps, and the page glides from where it was as an
/// animation of the window server: animating the position itself lays out the window with every frame.
@MainActor
final class PageGlide {
    private weak var anchor: NSView?
    /// Counted for the checks.
    static var started = 0

    func start(_ distance: CGFloat) {
        guard !Theme.reduceMotion, let layer = anchor?.enclosingScrollView?.documentView?.layer else { return }
        let glide = CASpringAnimation(perceptualDuration: Theme.Curve.moveDuration, bounce: 0)
        glide.keyPath = "position.y"
        glide.isAdditive = true
        // The conversation's layers count downwards, like its views.
        glide.fromValue = distance
        glide.toValue = 0
        glide.duration = glide.settlingDuration
        Self.started += 1
        layer.add(glide, forKey: nil)
    }

    struct Anchor: NSViewRepresentable {
        var glide: PageGlide
        func makeNSView(context: Context) -> NSView { let view = NSView(); glide.anchor = view; return view }
        func updateNSView(_ view: NSView, context: Context) { glide.anchor = view }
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
    /// The conversation scrolls on under the glass composer and softly fades out behind and below it (only a bar has that
    /// fading, an inset does not); in snapshots the composer sits on the chat's own colour.
    @ViewBuilder func composerBar<Bar: View>(@ViewBuilder _ bar: () -> Bar) -> some View {
        if Theme.drawsGlass { safeAreaBar(edge: .bottom, spacing: 0, content: bar).scrollEdgeEffectStyle(.soft, for: .bottom) }
        else { safeAreaInset(edge: .bottom, spacing: 0, content: bar) }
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

/// Scrolled up: a small round glass button back to the end; while an answer comes in or a question waits it says so.
private struct JumpToLatest: View {
    var words: String?
    var action: () -> Void
    private let hoverState = State(initialValue: false)

    var body: some View {
        Button(action: action) {
            HStack(spacing: Space.s) {
                if let words {
                    Text(words).font(Typo.footnote.weight(.medium))
                        .transition(.opacity.combined(with: .move(edge: .trailing)))
                }
                Image(systemName: "arrow.down").font(Typo.footnote.weight(.semibold))
            }
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, words == nil ? 0 : 14)
            .frame(minWidth: 32, minHeight: 32)
            .glass(16, interactive: true, lifted: hoverState.wrappedValue || words != nil)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering in withAnimation(Theme.quick) { hoverState.wrappedValue = hovering } }
        .animation(Theme.arrive, value: words)
        .help(T("Jump to the latest", table: "App"))
        .accessibilityLabel(words ?? T("Jump to the latest", table: "App"))
    }

    static func width(_ words: String?) -> CGFloat {
        guard let words else { return 32 }
        return (words as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium)]).width.rounded(.up) + 28 + Space.s + 12
    }
}
