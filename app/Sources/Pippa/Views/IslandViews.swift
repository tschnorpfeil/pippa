import PiRPC
import PippaCore
import SwiftUI

extension IslandStyle {
    static func white(_ opacity: Double) -> Color { Color.white.opacity(opacity) }
    static let accent = Color(red: 0x80 / 255, green: 0xB8 / 255, blue: 0xFF / 255)
    static let ok = Color(red: 0x45 / 255, green: 0xD9 / 255, blue: 0x7F / 255)
    static let bad = Color(red: 0xF8 / 255, green: 0x9D / 255, blue: 0xA4 / 255)
    /// The one primary button's fill, `Theme.accentFill` in dark mode: white text on it reads at 4.5:1.
    static let accentFill = Color(red: 0x1F / 255, green: 0x6F / 255, blue: 0xE0 / 255)

    // Type: SF Pro Rounded in four sizes (the wing's line is `IslandStatus.font`, 12 semibold).
    static let title = Font.system(size: 13, weight: .semibold, design: .rounded)
    static let body = Font.system(size: 13, design: .rounded)
    /// A question's quoted detail, and the buttons.
    static let detail = Font.system(size: 13, weight: .medium, design: .rounded)
    static let small = Font.system(size: 12, design: .rounded)
    static let caption = Font.system(size: 11, design: .rounded)

    // Motion: critically damped like the island's own springs (`IslandSpring`), so nothing overshoots.
    static let arrive = Animation.spring(response: 0.32, dampingFraction: 1)
    static let fade = Animation.easeOut(duration: 0.2)

    static func tint(_ tone: IslandStatus.Tone) -> Color {
        switch tone {
        case .done: ok
        case .failed: bad
        case .needsYou: accent
        case .rest, .working: white(secondary)
        }
    }
}

/// Left of the notch: Pippa's blue mark, and while she works her line beside it. Or the capsule under the menu bar
/// symbol.
struct IslandCompactView: View {
    @ObservedObject var island: Island
    /// Width of the camera housing; nil under the menu bar. The shape reaches into it up to 6 pt from its right edge.
    var housingWidth: CGFloat?

    var body: some View {
        let status = island.status
        Group {
            if let housingWidth {
                HStack(spacing: IslandStyle.wingGap) {
                    IslandMark(status: status, size: IslandStatus.markSize)
                    if status.showsCompact { IslandLine(status: status).transition(.opacity) }
                }
                .padding(.leading, IslandStyle.wingInset)
                .padding(.trailing, IslandStyle.wingGap + housingWidth - 6)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .animation(.easeOut(duration: 0.18), value: status.showsCompact)
            } else {
                // Under the menu bar symbol: the symbol right above is her mark, the capsule only says what she does.
                IslandLine(status: status)
                .padding(.leading, 12).padding(.trailing, 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        }
        .frame(maxHeight: .infinity)
        .environment(\.colorScheme, .dark)
    }
}

/// Pippa's mark, or her handwriting while words of the answer come in.
struct IslandMark: View {
    let status: IslandStatus
    let size: CGFloat

    var body: some View {
        ZStack {
            if status.writing {
                Scribble(size: size).transition(.opacity)
            } else {
                PippaMark(size: size, state: status.markState).transition(.opacity)
            }
        }
        .frame(width: size, height: size)
        .animation(.easeOut(duration: 0.18), value: status.writing)
    }
}

/// One line and its sign or progress ring.
struct IslandLine: View {
    let status: IslandStatus

    var body: some View {
        HStack(spacing: 6) {
            Text(status.label)
                .font(Font(IslandStatus.font as CTFont))
                .foregroundStyle(status.tone == .working ? IslandStyle.white(IslandStyle.secondary + 0.2) : IslandStyle.white(IslandStyle.primary))
                .lineLimit(1).truncationMode(.middle)
                .contentTransition(.opacity)
            if let progress = status.progress {
                IslandRing(progress: progress)
            } else if let symbol = status.symbol {
                Image(systemName: symbol).font(.system(size: 10, weight: .bold)).foregroundStyle(IslandStyle.tint(status.tone))
                    .frame(width: 12).transition(.opacity)
            }
        }
        // A new label crossfades while the wing's width follows its spring (IslandPresenter).
        .animation(IslandStyle.fade, value: status.label)
        .animation(IslandStyle.fade, value: status.symbol)
    }
}

struct IslandRing: View {
    let progress: Double
    var body: some View {
        ZStack {
            Circle().stroke(IslandStyle.white(0.2), lineWidth: 2)
            Circle().trim(from: 0, to: min(max(progress, 0), 1))
                .stroke(IslandStyle.white(IslandStyle.primary), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 12, height: 12)
    }
}

/// While the open panel's height springs to fit new content (`IslandPresenter`), how far its lower edge still is from
/// where the content ends: negative while it grows, positive while it shrinks, 0 at rest. Set on every frame.
@MainActor
final class IslandEdge: ObservableObject {
    @Published var lag: CGFloat = 0
}

/// The panel's last rows ride on its moving lower edge (`rides`), and what is above them is cut off where they begin
/// (`above`), so the two never overlap. Only this small view follows the edge on every frame, not what it wraps.
struct IslandEdgeFollow<Content: View>: View {
    enum Role { case above, rides }
    @ObservedObject var edge: IslandEdge
    let role: Role
    @ViewBuilder var content: Content

    var body: some View {
        switch role {
        case .rides: content.offset(y: edge.lag)
        case .above: content.mask(alignment: .top) { Rectangle().padding(.bottom, max(0, -edge.lag)) }
        }
    }
}

/// The open island: what Pippa is doing or said last, a question if she has one, and a field for a quick question.
struct IslandPanelView: View {
    @ObservedObject var island: Island
    @ObservedObject var chat: ChatModel
    @ObservedObject var setup: SetupModel
    @ObservedObject var approvals: Approvals
    var edge: IslandEdge
    var onHeight: (CGFloat) -> Void = { _ in }
    /// At the notch: the menu bar row beside the housing, where the header stays. Nil under the menu bar symbol.
    var menuBarRow: MenuBarRow?
    @FocusState private var fieldFocused: Bool
    @ObservedObject private var drop = DropFeedback.island
    @ObservedObject private var proactivity = ProactivityCoordinator.shared
    /// Dictation into the field, started only by the microphone button beside it.
    @ObservedObject private var voice = VoiceInputModel.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    struct MenuBarRow: Equatable {
        var height: CGFloat
        /// From the housing's left edge to the panel's right edge: the part of the row the header must leave free.
        var besideHousing: CGFloat
    }

    /// What the panel shows above its field: one at a time, crossfading.
    /// `proactive` is a calm notice: it ranks right above `empty`, so it never pushes a question, work, a download,
    /// the setup, an error or a fresh answer aside.
    private enum Phase: Hashable { case question(String), working, download, setup, failed, answer, proactive(UUID), empty }

    var body: some View {
        VStack(spacing: 0) {
            if let menuBarRow {
                // Mark and line stay in the menu bar, left of the camera; the panel only grows below it.
                header(markSize: IslandStatus.markSize)
                    .padding(.leading, IslandStyle.padding)
                    .padding(.trailing, IslandStyle.wingGap + menuBarRow.besideHousing)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: menuBarRow.height)
                    // As on the closed island, a click on the mark's row closes it.
                    .contentShape(Rectangle())
                    .onTapGesture { island.compactClicked() }
            }
            ZStack(alignment: .topLeading) {
                if island.dropMode { dropTray.transition(.opacity) } else { content.transition(.opacity) }
            }
            .animation(IslandStyle.fade, value: island.dropMode)
            .padding(.horizontal, IslandStyle.padding)
            .padding(.top, menuBarRow == nil ? IslandStyle.padding : IslandStyle.notchTop)
            .padding(.bottom, IslandStyle.padding)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onHeight($0) }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .fontDesign(.rounded)
        .environment(\.colorScheme, .dark)
        .onAppear { if island.wantsFocus { focusField() } }
        .onChange(of: island.focusToken) { focusField() }
        // The field stays usable while she answers, so it keeps the keyboard after Return; this brings it back if
        // something else took it.
        .onChange(of: chat.isAnswering) { _, answering in if !answering && island.isOpen { focusField() } }
        // The field comes back once a question is answered, with the keyboard if it was asked for.
        .onChange(of: approvals.questions.isEmpty) { _, empty in if empty && island.isOpen && island.wantsFocus { focusField() } }
    }

    /// While a question waits the field is hidden, and nothing asks for the keyboard there.
    private func focusField() {
        if approvals.questions.isEmpty { fieldFocused = true }
    }

    /// While files are dragged toward the island: one large target that lights up when they are over it.
    private var dropTray: some View {
        let over = drop.targeted
        let shape = RoundedRectangle(cornerRadius: IslandStyle.wellRadius, style: .continuous)
        return VStack(spacing: IslandStyle.buttonGap) {
            Image(systemName: "arrow.down.doc.fill")
                .font(.system(size: 26, weight: .medium))
                .foregroundStyle(over ? IslandStyle.accent : IslandStyle.white(IslandStyle.secondary))
            Text(T("Drop here for Pippa", table: "Island"))
                .font(IslandStyle.title).foregroundStyle(IslandStyle.white(IslandStyle.primary))
            Text(T("Then just ask what to do with it.", table: "Island"))
                .font(IslandStyle.small).foregroundStyle(IslandStyle.white(IslandStyle.secondary))
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 22).padding(.horizontal, IslandStyle.padding)
        .background(shape.fill(over ? IslandStyle.accent.opacity(0.14) : IslandStyle.white(0.06)))
        .overlay(shape.strokeBorder(IslandStyle.accent.opacity(over ? 1 : 0), lineWidth: 1))
        .animation(IslandStyle.fade, value: over)
        .accessibilityElement(children: .combine)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: IslandStyle.gap) {
            if menuBarRow == nil { header(markSize: 22) }
            IslandEdgeFollow(edge: edge, role: .above) {
                ZStack(alignment: .topLeading) {
                    main.transition(.opacity)
                }
                .animation(IslandStyle.fade, value: phase)
            }
            IslandEdgeFollow(edge: edge, role: .rides) { below }
        }
    }

    private var phase: Phase {
        if let question = approvals.questions.first { return .question(question.id) }
        if chat.isAnswering { return .working }
        if setupProgress != nil { return .download }
        if setupNeedsYou { return .setup }
        if let error = lastAnswer?.message.error, !error.isEmpty { return .failed }
        if let text = lastAnswer?.message.text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .answer }
        if let nudge = proactivity.activeNudge { return .proactive(nudge.id) }
        return .empty
    }

    /// The panel already says what she does: the step chain with "Thinking…" or "Writing…", the download line, or the
    /// "Set up my AI" button.
    private var panelShowsStatus: Bool { phase == .working || phase == .download || phase == .setup }

    @ViewBuilder private var main: some View {
        switch phase {
        case .question:
            if let question = approvals.questions.first { IslandQuestionText(request: question.request).id(question.id) }
        case .working:
            steps
        case .download:
            download(setupProgress ?? 0)
        case .setup:
            setupAction
        case .failed:
            VStack(alignment: .leading, spacing: IslandStyle.buttonGap) {
                Text(lastAnswer?.message.error ?? "")
                    .font(IslandStyle.body).foregroundStyle(IslandStyle.white(IslandStyle.primary - 0.1))
                    .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let failed = lastAnswer, !chat.isAnswering {
                    HStack(spacing: IslandStyle.buttonGap) {
                        if chat.offersResume(failed.message), let resumeAfter = failed.message.resumeAfter {
                            TimelineView(.explicit(ChatModel.resumeTicks(until: resumeAfter))) { context in
                                let left = Int(resumeAfter.timeIntervalSince(context.date).rounded(.up))
                                Button(left > 0 ? T("Continue in %lld s", table: "App", left) : T("Continue", table: "App")) {
                                    chat.resume(in: failed.conversationID)
                                }
                                .buttonStyle(IslandButtonStyle(prominent: left <= 0))
                                .monospacedDigit()
                                .disabled(left > 0)
                            }
                        } else {
                            Button(T("Try Again", table: "App")) {
                                chat.retry(in: failed.conversationID)
                            }
                            .buttonStyle(IslandButtonStyle(prominent: true))
                        }
                    }
                }
            }
        case .answer:
            // The answer as in the chat (bold, lists, headings, tables), scrolling inside the island when it is long.
            ScrollView {
                MarkdownText(text: lastAnswer?.message.result ?? "", style: .island)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // Room under the last line: the fade below only ever covers text that scrolls on.
                    .padding(.bottom, IslandStyle.gap)
            }
            .scrollIndicators(.never)
            .frame(maxHeight: 300)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.bottom, -6)
            .mask {
                VStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: IslandStyle.gap)
                }
            }
        case .proactive:
            if let nudge = proactivity.activeNudge { IslandNudgeCard(matter: nudge, coordinator: proactivity).id(nudge.id) }
        case .empty:
            VStack(alignment: .leading, spacing: IslandStyle.buttonGap) {
                // With a conversation to follow up, the field says "Follow up…": an invitation to ask anything would
                // say the opposite right above it.
                if island.followUp == nil {
                    Text(T("Ask me anything, or drop a file here.", table: "Island"))
                        .font(IslandStyle.body).foregroundStyle(IslandStyle.white(IslandStyle.secondary))
                }
                if let recent { recentRow(recent) }
            }
        }
    }

    /// Under what she says: the answers to a question, or any dropped files and the field beside "Open Pippa".
    @ViewBuilder private var below: some View {
        if let question = approvals.questions.first {
            IslandQuestionAnswers(question: question) { island.openChat(in: question.conversationID) }.id(question.id)
        } else {
            VStack(alignment: .leading, spacing: IslandStyle.gap) {
                if !chat.attachments.isEmpty { files }
                if voice.state != .idle { voiceRow.transition(.opacity) }
                HStack(spacing: IslandStyle.buttonGap) {
                    field
                    micButton
                    IslandAIBadge(setup: setup)
                    IslandOpenButton(hint: true) { island.openChat(in: conversationToOpen) }
                }
            }
        }
    }

    /// Beside the field, as quiet as the AI badge; red with a stop square while it listens.
    private var micButton: some View {
        let active = voice.isActive
        return Button { voice.toggle(into: chat) } label: {
            Image(systemName: active ? "stop.fill" : "mic.fill")
                .font(.system(size: active ? 10 : 12, weight: .semibold))
                .foregroundStyle(active ? IslandStyle.bad : IslandStyle.white(IslandStyle.secondary))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 28, height: IslandStyle.controlHeight)
                .background(Circle().fill(active ? IslandStyle.bad.opacity(0.16) : Color.clear).frame(width: 28, height: 28))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled((!active && chat.isAnswering) || voice.state == .stopping)
        .help(active ? T("Stop dictation and keep the words", table: "App")
              : T("Dictate on this Mac; nothing is sent until you press Send", table: "App"))
        .accessibilityLabel(active ? T("Stop dictation", table: "App") : T("Dictate", table: "App"))
    }

    /// Over the field while dictating: what happens, Done to keep the words, Cancel to put back what was typed.
    private var voiceRow: some View {
        HStack(spacing: IslandStyle.buttonGap) {
            switch voice.state {
            case .idle:
                EmptyView()
            case .preparing:
                ProgressView().controlSize(.mini)
                Text(T("Getting ready…", table: "App")).foregroundStyle(IslandStyle.white(IslandStyle.secondary))
                Spacer(minLength: 0)
                Button(T("Cancel", table: "App")) { voice.cancel() }.buttonStyle(IslandButtonStyle())
            case .listening:
                Circle().fill(IslandStyle.bad).frame(width: 7, height: 7).accessibilityHidden(true)
                Text(T("Listening…", table: "Island")).foregroundStyle(IslandStyle.white(IslandStyle.primary))
                Spacer(minLength: 0)
                Button(T("Cancel", table: "App")) { voice.cancel() }
                    .buttonStyle(IslandButtonStyle())
                    .help(T("Drop the dictated words", table: "App"))
                Button(T("Done", table: "Island")) { voice.stop() }
                    .buttonStyle(IslandButtonStyle(prominent: true))
                    .help(T("Stop dictation and keep the words", table: "App"))
            case .stopping:
                ProgressView().controlSize(.mini)
                Text(T("Writing down the last words…", table: "App")).foregroundStyle(IslandStyle.white(IslandStyle.secondary))
                Spacer(minLength: 0)
            case .denied:
                Image(systemName: "mic.slash").foregroundStyle(IslandStyle.bad).accessibilityHidden(true)
                Text(T("Pippa may not use the microphone.", table: "App"))
                    .foregroundStyle(IslandStyle.white(IslandStyle.primary))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button(T("Open System Settings…", table: "App")) {
                    NSWorkspace.shared.open(PermissionRepairTarget.microphone.settingsURL)
                }
                .buttonStyle(IslandButtonStyle())
                voiceDismiss
            case .failed(let error):
                Image(systemName: "exclamationmark.circle").foregroundStyle(IslandStyle.bad).accessibilityHidden(true)
                Text(VoiceInputModel.message(error))
                    .foregroundStyle(IslandStyle.white(IslandStyle.primary))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                voiceDismiss
            }
        }
        .font(IslandStyle.small)
        .accessibilityElement(children: .contain)
    }

    private var voiceDismiss: some View {
        Button { voice.dismissError() } label: {
            Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
                .foregroundStyle(IslandStyle.white(IslandStyle.secondary))
                .frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(T("Close", table: "App"))
        .accessibilityLabel(T("Close", table: "App"))
    }

    private var conversationToOpen: String? {
        switch phase {
        case .answer, .failed: lastAnswer?.conversationID
        case .empty: island.followUp?.id
        default: nil
        }
    }

    private func header(markSize: CGFloat) -> some View {
        HStack(spacing: markSize < 20 ? IslandStyle.wingGap : 10) {
            IslandMark(status: island.status, size: markSize)
            // In the menu bar row just her name and the sign: the panel below says what she does or asks. While she
            // works or loads her AI the panel says it too, so the header keeps her name instead of saying it twice.
            Text(island.status.tone == .rest || markSize < 20 || panelShowsStatus ? "Pippa" : island.status.label)
                .font(IslandStyle.title).monospacedDigit()
                .foregroundStyle(IslandStyle.white(IslandStyle.primary))
                .lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
            // Beside the notch the row has room for the name only; the panel below shows the question or the answer.
            if markSize >= 20, let symbol = island.status.symbol {
                Image(systemName: symbol).font(.system(size: 11, weight: .bold)).foregroundStyle(IslandStyle.tint(island.status.tone))
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// While she works: her steps as a chain, newest at the bottom, and what she is doing right now at its end: her
    /// thinking or the answer as it is written, the last few lines of it.
    private var steps: some View {
        let message = chat.answering?.messages.last
        let all = message?.steps ?? []
        let now = IslandChain.now(message: message, writing: chat.isWriting)
        // A running step is what she does right now: the chain ends on it.
        let running = all.contains { !$0.done }
        let shown = Array(all.suffix(IslandChain.shownSteps(all.count, nowRow: !running)))
        // A new step fades in and rises into place; the ones before it move up instead of jumping.
        let arrival = AnyTransition.asymmetric(insertion: .opacity.combined(with: .offset(y: IslandStyle.rise)), removal: .opacity)
        return VStack(alignment: .leading, spacing: 0) {
            if all.count > shown.count {
                IslandChainRow(node: .earlier, isFirst: true, isLast: false) {
                    Text(T("%lld earlier steps", table: "Island", all.count - shown.count))
                        .font(IslandStyle.caption).monospacedDigit()
                        .foregroundStyle(IslandStyle.white(IslandStyle.secondary))
                }
                .transition(.opacity)
            }
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, step in
                IslandChainRow(node: step.failed ? .failed : step.done ? .done : .running,
                               isFirst: index == 0 && all.count == shown.count, isLast: running && index == shown.count - 1) {
                    HStack(alignment: .firstTextBaseline, spacing: IslandStyle.buttonGap) {
                        Text(step.label).lineLimit(1).truncationMode(.middle)
                            .foregroundStyle(IslandStyle.white(step.done ? IslandStyle.secondary : IslandStyle.primary))
                        Spacer(minLength: 0)
                        // Where the time goes: the running step counts up, a finished one of a second or more says how
                        // long it took.
                        if !step.done, let started = step.started {
                            ElapsedSeconds(since: started).foregroundStyle(IslandStyle.white(IslandStyle.secondary))
                        } else if let duration = step.duration, duration >= 1 {
                            Text(WorkView.time(duration)).monospacedDigit().fixedSize()
                                .foregroundStyle(IslandStyle.white(IslandStyle.tertiary + 0.06))
                                .transition(.opacity)
                        }
                    }
                }
                .transition(arrival)
            }
            if !running {
                IslandChainRow(node: now.writing ? .writing : .thinking, isFirst: all.isEmpty, isLast: true) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline, spacing: IslandStyle.buttonGap) {
                            Text(chat.retryWait.map(ChatModel.retryLabel) ?? (now.writing ? T("Writing…", table: "App")
                                             : chat.startingAI && all.isEmpty ? T("Starting my AI…", table: "App") : T("Thinking…", table: "App")))
                                .foregroundStyle(IslandStyle.white(IslandStyle.primary))
                                .contentTransition(.opacity)
                            Spacer(minLength: 0)
                            // Since the last step ended (or the question went out): thinking and writing count up too.
                            if chat.retryWait == nil, let since = all.last?.ended ?? chat.answerStarted { ElapsedSeconds(since: since).foregroundStyle(IslandStyle.white(IslandStyle.secondary)) }
                        }
                        if let tail = now.tail { IslandAnswerTail(text: tail) }
                    }
                }
                .transition(arrival)
            }
        }
        .font(IslandStyle.small)
        // Reduce Motion: the chain changes at once.
        .animation(reduceMotion ? nil : IslandStyle.arrive, value: all.map(\.id))
        .animation(reduceMotion ? nil : IslandStyle.arrive, value: running)
        .animation(IslandStyle.fade, value: now.writing)
    }

    private var setupProgress: Double? {
        guard !setup.usesOnlineAI, case .downloading(let progress, _) = setup.state else { return nil }
        return progress
    }

    private var setupNeedsYou: Bool {
        guard !setup.usesOnlineAI else { return false }
        switch setup.state {
        case .askDownload, .failed: return true
        default: return false
        }
    }

    private func download(_ progress: Double) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ProgressView(value: min(max(progress, 0), 1)).progressViewStyle(.linear).tint(IslandStyle.white(IslandStyle.primary))
            Text(T("Loading my AI · %lld %%", table: "App", Int(progress * 100)))
                .font(IslandStyle.small).monospacedDigit().foregroundStyle(IslandStyle.white(IslandStyle.secondary))
        }
    }

    private var setupAction: some View {
        Button { island.openChat() } label: { Text(T("Set up my AI", table: "App")) }
            .buttonStyle(IslandButtonStyle(prominent: true))
    }

    /// The answer the person has not seen yet (`Island.freshAnswer`). An answer seen once is not shown again: the
    /// island then starts empty, with the latest conversation one click away.
    private var lastAnswer: (message: ChatMessage, conversationID: String)? {
        guard let id = island.freshAnswer else { return nil }
        for conversation in chat.conversations {
            if let message = conversation.messages.last(where: { $0.id == id }) { return (message, conversation.id) }
        }
        return nil
    }

    /// The latest conversation of the last day, to go back to from the empty island.
    private var recent: Conversation? {
        guard let latest = chat.conversations.max(by: { $0.updated < $1.updated }),
              latest.updated > Date().addingTimeInterval(-24 * 3600), !latest.messages.isEmpty else { return nil }
        return latest
    }

    /// One quiet row: the conversation's title and how long ago. A click (or ↑ in the empty field) goes on with it in
    /// the island and lights the row; the pencil (⌘N) in the field starts a new conversation again. The chat stays behind "Open Pippa".
    private func recentRow(_ conversation: Conversation) -> some View {
        let following = island.followUp?.id == conversation.id
        return HStack(spacing: IslandStyle.buttonGap) {
            Image(systemName: "arrow.uturn.backward").font(.system(size: 10, weight: .semibold))
                .foregroundStyle(IslandStyle.white(following ? IslandStyle.secondary : IslandStyle.tertiary + 0.1))
            Text(conversation.title).lineLimit(1).truncationMode(.tail)
                .foregroundStyle(IslandStyle.white(following ? IslandStyle.primary : IslandStyle.primary - 0.15))
            Text(Self.ago(conversation.updated)).fixedSize()
                .foregroundStyle(IslandStyle.white(IslandStyle.tertiary + 0.1))
            Spacer(minLength: 0)
        }
        .font(IslandStyle.small)
        .padding(.horizontal, 10).frame(height: IslandStyle.controlHeight)
        .background(RoundedRectangle(cornerRadius: IslandStyle.wellRadius, style: .continuous)
            .fill(IslandStyle.white(following ? 0.12 : 0.06)))
        .contentShape(Rectangle())
        .onTapGesture { island.continueConversation(conversation.id) }
        .help(following ? "" : T("Continue: %@", table: "Island", conversation.title) + " (↑)")
        .accessibilityElement(children: .contain)
        .accessibilityLabel(T("Continue: %@", table: "Island", conversation.title))
        .accessibilityAddTraits(following ? [.isSelected] : [.isButton])
        .accessibilityAction { island.continueConversation(conversation.id) }
    }

    /// "jetzt", "vor 4 Min.", "vor 2 Std." in the person's language; the first minute is "now", never seconds.
    private static func ago(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        formatter.dateTimeStyle = .named
        let seconds = max(0, Date().timeIntervalSince(date))
        return formatter.localizedString(fromTimeInterval: seconds < 60 ? 0 : -seconds)
    }

    private var files: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(chat.attachments, id: \.self) { url in
                HStack(spacing: 6) {
                    Image(systemName: "doc").foregroundStyle(IslandStyle.white(IslandStyle.secondary))
                    Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(IslandStyle.white(IslandStyle.primary))
                    Spacer(minLength: 0)
                    Button { chat.attachments.removeAll { $0 == url } } label: {
                        Image(systemName: "xmark").foregroundStyle(IslandStyle.white(IslandStyle.secondary))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(T("Remove", table: "App"))
                }
                .font(IslandStyle.small)
            }
        }
    }

    /// The quick question; it grows, "Open Pippa" beside it keeps its size. It says whether the question goes on with a
    /// recent conversation (`Island.followUp`); the pencil beside it starts a new one instead.
    private var field: some View {
        // While she answers the chain above says so; the field only waits for the next question.
        let followUp = chat.isAnswering ? nil : island.followUp
        let prompt = chat.isAnswering ? T("Next question…", table: "Island")
            // Which conversation it goes on with is right above: its answer, or the recent row on the empty island.
            : followUp != nil ? T("Follow up…", table: "Island") : T("Ask Pippa…", table: "App")
        return TextField(prompt, text: $chat.draft, prompt: Text(prompt).foregroundStyle(IslandStyle.white(IslandStyle.secondary)))
            .textFieldStyle(.plain)
            .font(IslandStyle.body)
            .foregroundStyle(IslandStyle.white(IslandStyle.primary))
            .focused($fieldFocused)
            .onSubmit { island.send() }
            // ↑ in the empty field goes on with the recent conversation shown above it, as a shell recalls the last line.
            .onKeyPress(.upArrow) {
                guard chat.draft.isEmpty, followUp == nil, !chat.isAnswering, let recent else { return .ignored }
                island.continueConversation(recent.id)
                return .handled
            }
            // Room for the pencil, so the text does not run under it.
            .padding(.trailing, followUp != nil ? 46 : 0)
            .islandWell()
            .overlay(alignment: .trailing) {
                if followUp != nil {
                    IslandNewConversationButton(island: island).padding(.trailing, 4).transition(.opacity)
                }
            }
    }
}

/// A calm notice: what kind it is, its title and short summary, and the person's four answers. Nothing happens
/// until one of them is clicked.
struct IslandNudgeCard: View {
    let matter: ProactiveMatter
    let coordinator: ProactivityCoordinator

    var body: some View {
        VStack(alignment: .leading, spacing: IslandStyle.buttonGap) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: IslandStyle.buttonGap) {
                    Text(kindLabel)
                        .font(IslandStyle.caption.weight(.semibold))
                        .foregroundStyle(IslandStyle.accent)
                    Spacer(minLength: 0)
                    if othersWaiting {
                        Button(T("%lld ready in For You", table: "Island", coordinator.openMatters.count)) { coordinator.openDesk() }
                            .buttonStyle(.plain)
                            .font(IslandStyle.caption.weight(.medium))
                            .foregroundStyle(IslandStyle.white(IslandStyle.secondary))
                            .lineLimit(1).fixedSize()
                            .help(T("Show everything Pippa prepared", table: "Island"))
                    }
                }
                Text(matter.title)
                    .font(IslandStyle.title).foregroundStyle(IslandStyle.white(IslandStyle.primary))
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .contain)
            if !matter.summary.isEmpty {
                // A long brief scrolls inside the island instead of growing it.
                ScrollView {
                    Text(matter.summary)
                        .font(IslandStyle.small).foregroundStyle(IslandStyle.white(IslandStyle.secondary))
                        .lineSpacing(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .scrollIndicators(.never)
                .frame(maxHeight: 160)
                .fixedSize(horizontal: false, vertical: true)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: IslandStyle.buttonGap) { mainButtons; Spacer(minLength: 0); muteButton }
                VStack(alignment: .leading, spacing: IslandStyle.buttonGap) {
                    HStack(spacing: IslandStyle.buttonGap) { mainButtons }
                    muteButton
                }
            }
        }
    }

    @ViewBuilder private var mainButtons: some View {
        Button(T("Open in Chat", table: "Island")) { coordinator.openInChat(matter) }
            .buttonStyle(IslandButtonStyle(prominent: true))
        Button(T("Done", table: "Island")) { coordinator.markDone(matter) }
            .buttonStyle(IslandButtonStyle())
        Button(T("Later", table: "Island")) { coordinator.snooze(matter) }
            .buttonStyle(IslandButtonStyle())
            .help(T("Again in about three hours", table: "Island"))
    }

    private var muteButton: some View {
        Button(T("Mute this kind", table: "Island")) { coordinator.muteKind(matter.kind, dismissing: matter) }
            .buttonStyle(IslandButtonStyle())
            .opacity(0.75)
    }

    /// More than this one is waiting: the way to all of them.
    private var othersWaiting: Bool { coordinator.openMatters.count > 1 }

    private var kindLabel: String {
        switch matter.kind {
        case .morningBrief: T("Morning brief", table: "Island")
        case .watchedFile: T("New file", table: "Island")
        case .followUp: T("Follow-up", table: "Island")
        case .routine: T("Routine", table: "Island")
        case .calendarChange: T("Calendar change", table: "Island")
        case .reminderDue: T("Due reminder", table: "Island")
        }
    }
}

/// The working state's chain: nodes on a thin line, one row per step.
enum IslandChain {
    enum Node { case earlier, done, running, failed, thinking, writing }

    /// Rows the chain may take, counting "n earlier steps" and the thinking/writing row. A fixed budget keeps the island's
    /// height still while she works: with four steps plus a row that came and went at every step, it grew and shrank
    /// by a row each time.
    static let rows = 4

    /// How many of `steps` show, so that the earlier-row, the shown steps and the now-row together never exceed `rows`.
    static func shownSteps(_ steps: Int, nowRow: Bool) -> Int {
        let room = rows - (nowRow ? 1 : 0)
        return steps <= room ? steps : room - 1
    }

    /// What she is doing right now and, while she writes, the answer so far. Her thinking stays out of the island: it
    /// is her working notes (often in English, about her own instructions), it races, and "Thinking…" with the seconds
    /// says enough here. The chat window still shows it.
    @MainActor
    static func now(message: ChatMessage?, writing: Bool) -> (writing: Bool, tail: String?) {
        let running = message?.steps.contains { !$0.done } ?? false
        if writing && !running { return (true, tail(message?.text)) }
        return (false, nil)
    }

    /// The answer as plain flowing text, from a start that rarely moves (`IslandTail`).
    static func tail(_ text: String?) -> String? {
        guard var text = text else { return nil }
        text = text.replacingOccurrences(of: #"[*#`>|_]+"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : IslandTail.window(text)
    }
}

/// The answer as it is written: at most its last three lines, anchored at the bottom. Earlier lines keep their wrap and
/// slide up when a new one starts, fading out at the top; once three lines are full the island's height stays put.
struct IslandAnswerTail: View {
    let text: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// More than three lines: only then is there something above to fade.
    private let overflowsState = State(initialValue: false)

    /// Three lines of `IslandStyle.small` (12 pt) with the 2 pt spacing below.
    private static let threeLines: CGFloat = {
        let font = NSFont.systemFont(ofSize: 12)
        return 3 * (font.ascender - font.descender + font.leading).rounded(.up) + 2 * 2
    }()

    var body: some View {
        Text(text)
            .foregroundStyle(IslandStyle.white(IslandStyle.secondary + 0.1))
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: Bool.self) { $0.size.height > Self.threeLines + 0.5 } action: { overflowsState.wrappedValue = $0 }
            .frame(maxHeight: Self.threeLines, alignment: .bottom)
            .clipped()
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 8)
                    Color.black
                }
                // An answer that fits has nothing above it to fade.
                .padding(.top, overflowsState.wrappedValue ? 0 : -8)
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: text)
    }
}

struct IslandChainRow<Label: View>: View {
    let node: IslandChain.Node
    let isFirst: Bool
    let isLast: Bool
    @ViewBuilder var label: Label

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            nodeView
                .frame(width: 14, height: 16)
                .frame(maxHeight: .infinity, alignment: .top)
                .background(alignment: .top) {
                    // The line through the nodes: from the row above into the one below.
                    VStack(spacing: 0) {
                        Rectangle().fill(isFirst ? .clear : IslandStyle.white(0.16)).frame(width: 1, height: 3)
                        Spacer(minLength: 0).frame(height: 10)
                        Rectangle().fill(isLast ? .clear : IslandStyle.white(0.16)).frame(width: 1)
                    }
                }
            label
                .frame(minHeight: 16, alignment: .leading)
                .padding(.bottom, isLast ? 0 : 6)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var nodeView: some View {
        switch node {
        case .earlier:
            Circle().fill(IslandStyle.white(0.22)).frame(width: 4, height: 4)
        case .done:
            Image(systemName: "checkmark").font(.system(size: 8, weight: .bold))
                .foregroundStyle(IslandStyle.white(IslandStyle.secondary))
                .frame(width: 12, height: 12).background(Circle().fill(IslandStyle.white(0.1)))
        case .running:
            SpinRing(size: 11, lineWidth: 1.5, color: IslandStyle.accent)
        case .failed:
            Image(systemName: "exclamationmark").font(.system(size: 8, weight: .bold)).foregroundStyle(IslandStyle.bad)
                .frame(width: 12, height: 12).background(Circle().fill(IslandStyle.bad.opacity(0.16)))
        case .thinking, .writing:
            // Not her mark or her handwriting: the header above already shows them, once is enough.
            Image(systemName: "ellipsis").font(.system(size: 10, weight: .bold))
                .foregroundStyle(IslandStyle.accent)
                .symbolEffect(.variableColor.iterative, options: .repeating)
        }
    }
}
