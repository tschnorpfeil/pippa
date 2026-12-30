import AppKit
import Combine
import PiRPC
import PippaCore
import SwiftUI

extension IslandStyle {
    static func white(_ opacity: Double) -> Color { Color.white.opacity(opacity) }
    static let accent = Color(red: 0x80 / 255, green: 0xB8 / 255, blue: 0xFF / 255)
    static let ok = Color(red: 0x45 / 255, green: 0xD9 / 255, blue: 0x7F / 255)
    static let warn = Color(red: 0xF5 / 255, green: 0xB8 / 255, blue: 0x41 / 255)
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
    static let arrive = Theme.Curve.move
    static let fade = Theme.Curve.fade

    static func tint(_ tone: IslandStatus.Tone) -> Color {
        switch tone {
        case .done: ok
        case .failed: bad
        case .needsYou, .notice: accent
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
                    IslandMark(status: status, size: IslandStatus.markSize,
                               hovered: island.isCompactHovered, pulseToken: island.pulseToken)
                    if status.showsCompact { IslandLine(status: status).transition(.opacity) }
                }
                .padding(.leading, IslandStyle.wingInset)
                .padding(.trailing, IslandStyle.wingGap + housingWidth - 6)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .overlay(alignment: .bottom) {
                    if status.tone == .working {
                        IslandCompactProgressLine(progress: status.progress)
                            .padding(.leading, IslandStyle.wingInset)
                            .padding(.trailing, housingWidth - 6 + 6)
                            .padding(.bottom, 1)
                    }
                }
                .animation(IslandStyle.fade, value: status.showsCompact)
            } else {
                // Under the menu bar symbol: the symbol right above is her mark, the capsule only says what she does.
                IslandLine(status: status)
                .padding(.leading, 12).padding(.trailing, 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .overlay(alignment: .bottom) {
                    if status.tone == .working {
                        IslandCompactProgressLine(progress: status.progress)
                            .padding(.horizontal, 12)
                            .padding(.bottom, 1)
                    }
                }
            }
        }
        .frame(maxHeight: .infinity)
        .environment(\.colorScheme, .dark)
    }
}

/// Crisp 1.5 pt bottom progress bar (determinate) or ultra-subtle gliding sheen (indeterminate) while working.
/// Only mounted while `status.tone == .working` (zero CPU at rest) and static under Reduce Motion.
private struct IslandCompactProgressLine: View {
    let progress: Double?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            let width = max(0, geo.size.width)
            if let progress {
                let fraction = min(max(progress, 0), 1)
                ZStack(alignment: .leading) {
                    Capsule().fill(IslandStyle.white(0.14))
                    Capsule().fill(IslandStyle.accent).frame(width: width * fraction)
                }
            } else if reduceMotion {
                Capsule().fill(IslandStyle.accent.opacity(0.45))
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { context in
                    let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.8) / 1.8
                    let sheenWidth = max(24, width * 0.42)
                    let travel = width + sheenWidth
                    let offsetX = CGFloat(phase) * travel - sheenWidth
                    ZStack(alignment: .leading) {
                        Capsule().fill(IslandStyle.white(0.10))
                        Capsule()
                            .fill(LinearGradient(colors: [.clear, IslandStyle.accent.opacity(0.75), .clear],
                                                 startPoint: .leading, endPoint: .trailing))
                            .frame(width: sheenWidth)
                            .offset(x: offsetX)
                    }
                    .clipShape(Capsule())
                }
            }
        }
        .frame(height: 1.5)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Pippa's mark, or her handwriting while words of the answer come in. Keeps `PippaMark` mounted so completion pulses
/// fire seamlessly even when transitioning straight out of handwriting.
struct IslandMark: View {
    let status: IslandStatus
    let size: CGFloat
    var hovered = false
    var pulseToken = 0

    var body: some View {
        ZStack {
            PippaMark(size: size, state: status.writing ? .ruht : status.markState,
                      hovered: hovered, pulseToken: pulseToken)
                .opacity(status.writing ? 0 : 1)
            if status.writing {
                Scribble(size: size).transition(.opacity)
            }
        }
        .frame(width: size, height: size)
        .animation(IslandStyle.fade, value: status.writing)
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

/// While the open panel's height or opening progress springs (`IslandPresenter`), drives only the lightweight edge
/// wrappers so `IslandPanelView` does not rebuild on every display frame.
@MainActor
final class IslandEdge: ObservableObject {
    @Published var lag: CGFloat = 0
    /// Vertical settle offset applied strictly to drawer content below `menuBarRow` while opening.
    @Published var drawerOffset: CGFloat = 0
    /// How far the row with her mark stands from its place in the open panel: at the notch it travels with the shape's left
    /// edge, exactly over the closed island's mark, so there is one mark and it moves.
    @Published var headerShift: CGFloat = 0
    /// Opacity of drawer content below `menuBarRow` (`0...1`), letting the notch header crossfade without blinking.
    @Published var drawerAlpha: CGFloat = 1
}

/// Applies opening drop-in offset and opacity only to the drawer body below the menu bar row.
private struct IslandDrawerMotion<Content: View>: View {
    @ObservedObject var edge: IslandEdge
    @ViewBuilder var content: Content

    var body: some View {
        content
            .offset(y: -edge.drawerOffset)
            .opacity(edge.drawerAlpha)
    }
}

/// Moves the row with her mark while the island opens and closes (`IslandEdge.headerShift`).
private struct IslandHeaderMotion<Content: View>: View {
    @ObservedObject var edge: IslandEdge
    @ViewBuilder var content: Content

    var body: some View { content.offset(x: edge.headerShift) }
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
    @ObservedObject private var tasks = TaskEngine.shared
    @ObservedObject private var settingsModel = SettingsModel.shared
    /// Dictation into the field, started only by the microphone button beside it.
    @ObservedObject private var voice = VoiceInputModel.shared
    /// Text selected in the app in front, and what became of it.
    @ObservedObject private var selection = IslandSelection.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    struct MenuBarRow: Equatable {
        var height: CGFloat
        /// From the housing's left edge to the panel's right edge: the part of the row the header must leave free.
        var besideHousing: CGFloat
    }

    /// What the panel shows above its field: one at a time, crossfading.
    /// `proactive` is a calm notice: it ranks right above `empty`, so it never pushes a question, work, a download,
    /// the setup, an error or a fresh answer aside.
    private enum Phase: Hashable { case question(String), working, makingPDF, download, setup, failed, answer, selected, event(String), proactive(UUID), empty, tasks }

    var body: some View {
        VStack(spacing: 0) {
            if let menuBarRow {
                // Mark and line stay in the menu bar, left of the camera; the panel only grows below it.
                IslandHeaderMotion(edge: edge) { header(markSize: IslandStatus.markSize) }
                    .padding(.leading, IslandStyle.padding)
                    .padding(.trailing, IslandStyle.wingGap + menuBarRow.besideHousing)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: menuBarRow.height)
                    // As on the closed island, a click on the mark's row closes it.
                    .contentShape(Rectangle())
                    .onTapGesture { island.compactClicked() }
            }
            IslandDrawerMotion(edge: edge) {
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
        }
        // `minHeight` 0: for the moment before the panel follows a taller content, the content still hangs from the top.
        .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
        .fontDesign(.rounded)
        .environment(\.colorScheme, .dark)
        .onAppear { if island.wantsFocus { focusField() } }
        // Seen after a moment: the selected text may still take the card's place, or an answered question close the island.
        .task(id: shownNotice) {
            guard let shownNotice, (try? await Task.sleep(for: .milliseconds(500))) != nil else { return }
            island.noticeShown(shownNotice)
        }
        .onChange(of: island.focusToken) { focusField() }
        // The field stays usable while she answers, so it keeps the keyboard after Return; this brings it back if
        // something else took it.
        .onChange(of: chat.isAnswering) { _, answering in if !answering && island.isOpen { focusField() } }
        // The field comes back once a question is answered, with the keyboard if it was asked for.
        .onChange(of: approvals.questions.isEmpty) { _, empty in if empty && island.isOpen && island.wantsFocus { focusField() } }
    }


    /// While a question waits (or dead setup input is hidden) nothing asks for the keyboard there.
    private func focusField() {
        if approvals.questions.isEmpty && !hidesDeadInput { fieldFocused = true }
    }

    /// While files are dragged toward the island: a payload-aware magnetic target that lights up when over it.
    private var dropTray: some View {
        let over = drop.targeted
        let preview = island.dragPreview
        let icon: String
        let title: String
        let subtitle: String
        switch preview?.kind {
        case .pdfReady:
            icon = "doc.richtext.fill"
            title = (preview?.count ?? 1) > 1
                ? T("Drop %lld files for Pippa", table: "Island", preview?.count ?? 2)
                : T("Drop here for Pippa", table: "Island")
            subtitle = T("Make One PDF, summarize, or ask anything.", table: "Island")
        case .mail:
            icon = "envelope.fill"
            title = T("Drop mail for Pippa", table: "Island")
            subtitle = T("Summarize, find deadlines, or draft a reply.", table: "Island")
        case .files, nil:
            icon = "arrow.down.doc.fill"
            title = (preview?.count ?? 1) > 1
                ? T("Drop %lld files for Pippa", table: "Island", preview?.count ?? 2)
                : T("Drop here for Pippa", table: "Island")
            subtitle = T("Then just ask what to do with it.", table: "Island")
        }
        let shape = RoundedRectangle(cornerRadius: IslandStyle.wellRadius, style: .continuous)
        return VStack(spacing: IslandStyle.buttonGap) {
            Image(systemName: icon)
                .font(.system(size: 26, weight: .medium))
                .foregroundStyle(over ? IslandStyle.accent : IslandStyle.white(IslandStyle.secondary))
                .contentTransition(.symbolEffect(.replace))
            Text(title)
                .font(IslandStyle.title).foregroundStyle(IslandStyle.white(IslandStyle.primary))
            Text(subtitle)
                .font(IslandStyle.small).foregroundStyle(IslandStyle.white(IslandStyle.secondary))
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 22).padding(.horizontal, IslandStyle.padding)
        .background(shape.fill(over ? IslandStyle.accent.opacity(0.16) : IslandStyle.white(0.06)))
        .overlay(
            shape.strokeBorder(
                LinearGradient(
                    colors: [IslandStyle.accent.opacity(over ? 0.95 : 0), IslandStyle.accent.opacity(over ? 0.35 : 0)],
                    startPoint: .top, endPoint: .bottom
                ),
                lineWidth: 1.25
            )
        )
        .scaleEffect(over && !reduceMotion ? 1.03 : 1.0)
        .animation(reduceMotion ? nil : IslandStyle.arrive, value: over)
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

    private var preparedFilesCard: PreparedFilesCard? {
        lastAnswer?.message.cards.compactMap { card -> PreparedFilesCard? in
            if case .preparedFiles(let prepared) = card, !card.finishedFiles.isEmpty { return prepared }
            return nil
        }.first
    }

    /// Drafts Pippa saved in Mail: their text belongs to the answer.
    private var draftCards: [MailDraftCard] {
        (lastAnswer?.message.cards ?? []).compactMap { if case .mailDraft(let draft) = $0 { draft } else { nil } }
    }

    private var hasDisplayableAnswer: Bool {
        if preparedFilesCard != nil || !draftCards.isEmpty { return true }
        if let text = lastAnswer?.message.text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        return false
    }

    /// Hides the dead "Ask Pippa…" field and mic while setup/download blocks answering (One PDF shelf still works).
    private var hidesDeadInput: Bool {
        !setup.canAnswer && !chat.isAnswering && !chat.isMakingPDF && (setupNeedsYou || setupProgress != nil)
    }

    private var phase: Phase {
        if let question = approvals.questions.first { return .question(question.id) }
        if chat.isAnswering { return .working }
        if chat.isMakingPDF { return .makingPDF }
        if let error = lastAnswer?.message.error, !error.isEmpty { return .failed }
        if hasDisplayableAnswer { return .answer }
        if setupProgress != nil { return .download }
        if setupNeedsYou { return .setup }
        // Selected text comes first: the person has just pressed the shortcut on it.
        if selection.offered != nil { return .selected }
        if selection.asksAboutApp { return .empty }
        if let event = island.upcoming?.event { return .event(event.id) }
        if !tasks.news.isEmpty { return .tasks }
        if let nudge = proactivity.activeNudge { return .proactive(nudge.id) }
        return .empty
    }

    /// The notice whose card is in view.
    private var shownNotice: UUID? {
        if island.isOpen, !island.dropMode, case .proactive(let id) = phase { id } else { nil }
    }

    /// The panel already says what she does: the step chain with "Thinking…" or "Writing…", the PDF progress,
    /// the download line, the setup action, or the event.
    private var panelShowsStatus: Bool {
        switch phase {
        case .working, .makingPDF, .download, .setup, .selected, .event: true
        default: false
        }
    }

    @ViewBuilder private var main: some View {
        switch phase {
        case .question:
            if let question = approvals.questions.first { IslandQuestionText(request: question.request).id(question.id) }
        case .working:
            steps
        case .makingPDF:
            HStack(spacing: IslandStyle.buttonGap) {
                SpinRing(size: 14, lineWidth: 1.75, color: IslandStyle.accent)
                Text(T("Making one PDF…", table: "App"))
                    .font(IslandStyle.detail)
                    .foregroundStyle(IslandStyle.white(IslandStyle.primary))
                Spacer(minLength: 0)
                Button(T("Cancel", table: "App")) { chat.stopPDF() }
                    .buttonStyle(IslandButtonStyle())
            }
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
            VStack(alignment: .leading, spacing: IslandStyle.buttonGap) {
                if let card = preparedFilesCard {
                    IslandPreparedPDFCard(card: card, canAsk: setup.canAnswer) { file in
                        island.askAboutFile(file)
                    }
                }
                let result = lastAnswer?.message.result ?? ""
                let newText = selectionText
                let written = newText == nil && !result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                if written || !draftCards.isEmpty {
                    // The answer as in the chat (bold, lists, headings, tables), scrolling inside the island when it is long.
                    ScrollView {
                        VStack(alignment: .leading, spacing: IslandStyle.buttonGap) {
                            if written { MarkdownText(text: result, style: .island) }
                            ForEach(Array(draftCards.enumerated()), id: \.offset) { MailDraftCardView(card: $1, island: true) }
                        }
                            // Another answer brings its own cards, not these ones unfolded.
                            .id(lastAnswer?.message.id)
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
                }
                ForEach(savedFiles, id: \.self) { IslandFileRow(file: $0) }
                if let job = resultJob {
                    IslandSelectionResult(text: newText, answer: result, job: job, model: selection)
                }
                if let answer = lastAnswer { nextSteps(answer.message, in: answer.conversationID) }
            }
        case .selected:
            if let text = selection.offered { IslandSelectionCard(selection: text, model: selection) }
        case .event:
            if let upcoming = island.upcoming {
                VStack(alignment: .leading, spacing: IslandStyle.gap) {
                    selectionLine
                    IslandEventCard(upcoming: upcoming) { island.settle(upcoming.event, opensLink: $0) }
                }
            }
        case .tasks:
            VStack(alignment: .leading, spacing: IslandStyle.gap) {
                if selection.note != nil { selectionLine }
                IslandTasksCard(engine: tasks)
            }
        case .proactive:
            if let nudge = proactivity.activeNudge {
                VStack(alignment: .leading, spacing: IslandStyle.gap) {
                    if selection.note != nil { selectionLine }
                    IslandNudgeCard(matter: nudge, coordinator: proactivity).id(nudge.id)
                }
            }
        case .empty:
            // Only what the field below does not offer already: it has the question, the microphone and the follow-up, and
            // files are dropped anywhere on the island. The invitation is for an island with nothing else to show.
            VStack(alignment: .leading, spacing: IslandStyle.buttonGap) {
                let ready = proactivity.settings.enabled && proactivity.activeNudge == nil && !proactivity.openMatters.isEmpty
                selectionLine
                if showsFrontAppPill { frontAppPill }
                if ready { readyForYouPill }
                if let recent {
                    recentRow(recent)
                } else if !showsFrontAppPill, !ready, !showsSelectionLine, chat.attachments.isEmpty {
                    Text(T("Ask me anything, or drop a file here.", table: "Island"))
                        .font(IslandStyle.body).foregroundStyle(IslandStyle.white(IslandStyle.secondary))
                }
            }
        }
    }

    /// The new text for the selection this answer is about.
    private var selectionText: String? { lastAnswer.flatMap { selection.text(in: $0.message, of: $0.conversationID) } }

    /// The selection this answer is about, when there is something to do with its text.
    private var resultJob: IslandSelection.Job? {
        guard let job = selection.job, job.task != .explain, job.conversation == lastAnswer?.conversationID, selectionText != nil || job.task != .own else { return nil }
        return job
    }

    /// The person is at work on a selection: nothing else asks for a glance then.
    private var isAboutSelection: Bool { selection.offered != nil || selection.asksAboutApp || (phase == .answer && resultJob != nil) }

    /// Documents this answer saved. One PDF has its own card.
    private var savedFiles: [URL] {
        (lastAnswer?.message.cards ?? []).flatMap { card in if case .savedDocument = card { card.finishedFiles } else { [URL]() } }
    }

    private var showsSelectionLine: Bool {
        selection.note != nil || (setup.canAnswer && IslandSelectionHint.shows(selection.reading, hidden: selection.offerHidden))
    }

    /// What Replace did, or why there is no selected text, at the top of an island with nothing more important.
    @ViewBuilder private var selectionLine: some View {
        if let note = selection.note {
            IslandSelectionNote(note: note, model: selection)
        } else if showsSelectionLine {
            IslandSelectionHint(reading: selection.reading, model: selection)
        }
    }

    @ViewBuilder private func nextSteps(_ message: ChatMessage, in conversation: String) -> some View {
        let steps = IslandNextSteps.steps(for: message, in: conversation)
        if !steps.isEmpty {
            IslandFlow { ForEach(steps) { step in IslandQuickPill(symbol: step.symbol, title: step.title) { island.take(step) } } }
        }
    }

    private var showsFrontAppPill: Bool {
        (chat.frontApp == "Mail" || chat.frontApp == "Safari") && !settingsModel.isRestrictedOnline
            && chat.attachments.isEmpty && chat.draft.isEmpty && island.followUp == nil && !voice.isActive && setup.canAnswer
    }

    /// What the person has open in Mail or Safari, one tap away (never steals focus).
    private var frontAppPill: some View {
        Group {
            if chat.frontApp == "Mail" {
                IslandQuickPill(symbol: "envelope", title: T("This mail", table: "Island")) {
                    island.sendQuickPrompt(T("Summarize the mail I have open in Mail and tell me if anything needs a reply.", table: "Island"))
                }
            } else {
                IslandQuickPill(symbol: "safari", title: T("This page", table: "Island")) {
                    island.sendQuickPrompt(T("Summarize the web page I have open in Safari.", table: "Island"))
                }
            }
        }
    }

    private var readyForYouPill: some View {
        Button { proactivity.openDesk() } label: {
            HStack(spacing: 6) {
                Circle().fill(IslandStyle.accent).frame(width: 6, height: 6).accessibilityHidden(true)
                Text(T("%lld ready in For You", table: "Island", proactivity.openMatters.count))
                    .font(IslandStyle.small.weight(.medium))
                    .foregroundStyle(IslandStyle.white(IslandStyle.primary))
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(IslandStyle.white(IslandStyle.secondary))
            }
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(Capsule().fill(IslandStyle.white(0.08)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(T("Show everything Pippa prepared", table: "Island"))
    }

    private var showsStopInIsland: Bool { chat.isAnswering || chat.isMakingPDF }

    private var showsSendInIsland: Bool {
        !showsStopInIsland && setup.canAnswer && chat.hasIslandQuestion
    }

    /// Under what she says: the answers to a question, or any dropped files and the field beside "Open Pippa".
    @ViewBuilder private var below: some View {
        if let question = approvals.questions.first {
            IslandQuestionAnswers(question: question) { island.openChat(in: question.conversationID) }.id(question.id)
        } else {
            VStack(alignment: .leading, spacing: IslandStyle.gap) {
                if let upcoming = island.upcoming, phase != .event(upcoming.event.id), !isAboutSelection {
                    IslandEventCard(upcoming: upcoming, slim: true) { island.settle(upcoming.event, opensLink: $0) }
                }
                if let text = selection.offered, phase != .selected { IslandSelectionCard(selection: text, model: selection) }
                if !chat.attachments.isEmpty { filesShelf }
                if hidesDeadInput {
                    HStack(spacing: IslandStyle.buttonGap) {
                        if setup.usesOnlineAI { IslandAIBadge(setup: setup) }
                        Spacer(minLength: 0)
                        IslandOpenButton(hint: true) { island.openChat(in: conversationToOpen) }
                    }
                } else {
                    if voice.state != .idle { voiceRow.transition(.opacity) }
                    HStack(spacing: IslandStyle.buttonGap) {
                        field
                        if setup.usesOnlineAI { IslandAIBadge(setup: setup) }
                        IslandOpenButton(hint: true) { island.openChat(in: conversationToOpen) }
                    }
                    .animation(reduceMotion ? nil : IslandStyle.fade, value: showsStopInIsland)
                    .animation(reduceMotion ? nil : IslandStyle.fade, value: showsSendInIsland)
                }
            }
        }
    }

    /// Visible 28 pt circular Stop or Send button; hidden while idle and empty so the bar stays minimal and wide.
    private var sendOrStopButton: some View {
        let stops = showsStopInIsland
        return Button {
            if stops { chat.stopActiveWork() } else { island.send() }
        } label: {
            Image(systemName: stops ? "stop.fill" : "arrow.up")
                .font(.system(size: stops ? 10 : 12, weight: .bold))
                .foregroundStyle(Color.white)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 28, height: IslandStyle.controlHeight)
                .background(Circle().fill(stops ? IslandStyle.white(0.18) : IslandStyle.accentFill).frame(width: 26, height: 26))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(stops ? T("Stop", table: "App") : T("Send", table: "App"))
        .accessibilityLabel(stops ? T("Stop", table: "App") : T("Send", table: "App"))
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
                IslandVoiceBars(meter: voice.meter)
                Text(T("Listening…", table: "Island")).foregroundStyle(IslandStyle.white(IslandStyle.primary))
                Spacer(minLength: 0)
                Button(T("Cancel", table: "App")) { voice.cancel() }
                    .buttonStyle(IslandButtonStyle())
                    .help(T("Drop the dictated words", table: "App"))
                Button(T("Done", table: "Views")) { voice.stop() }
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
            IslandMark(status: island.status, size: markSize, pulseToken: island.pulseToken)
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
                                .foregroundStyle(IslandStyle.white(IslandStyle.faint(IslandStyle.tertiary + 0.06)))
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
                        if now.writing, let message, let words = chat.liveWords(of: message.id) { IslandLiveTail(words: words).id(message.id) }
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
        VStack(alignment: .leading, spacing: IslandStyle.buttonGap) {
            Text(T("Finish setting up Pippa to ask questions here. You can already drop photos or PDFs for One PDF.", table: "Island"))
                .font(IslandStyle.small)
                .foregroundStyle(IslandStyle.white(IslandStyle.secondary))
                .fixedSize(horizontal: false, vertical: true)
            Button { island.openChat() } label: { Text(T("Set up Pippa", table: "Island")) }
                .buttonStyle(IslandButtonStyle(prominent: true))
        }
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
                .foregroundStyle(IslandStyle.white(following ? IslandStyle.secondary : IslandStyle.faint(IslandStyle.tertiary + 0.1)))
            Text(conversation.title).lineLimit(1).truncationMode(.tail)
                .foregroundStyle(IslandStyle.white(following ? IslandStyle.primary : IslandStyle.primary - 0.15))
            Text(Self.ago(conversation.updated)).fixedSize()
                .foregroundStyle(IslandStyle.white(IslandStyle.faint(IslandStyle.tertiary + 0.1)))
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

    /// Sleek horizontal thumbnail shelf plus up to 3 deterministic smart action pills above the focused field.
    private var filesShelf: some View {
        let actions = IslandFileActions.actions(for: chat.attachments, canMakePDF: chat.canMakePDF,
                                                isMakingPDF: chat.isMakingPDF, canAnswer: setup.canAnswer)
        return VStack(alignment: .leading, spacing: IslandStyle.buttonGap) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(chat.attachments, id: \.self) { url in
                        HStack(spacing: 6) {
                            NativeFileThumbnail(url: url, size: CGSize(width: 28, height: 28))
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            Text(url.lastPathComponent)
                                .font(IslandStyle.small)
                                .foregroundStyle(IslandStyle.white(IslandStyle.primary))
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .frame(maxWidth: 120, alignment: .leading)
                            Button { chat.attachments.removeAll { $0 == url } } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(IslandStyle.white(IslandStyle.secondary))
                                    .frame(width: 18, height: 18)
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .help(T("Remove", table: "App"))
                            .accessibilityLabel(T("Remove", table: "App"))
                        }
                        .padding(.leading, 5)
                        .padding(.trailing, 6)
                        .padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(IslandStyle.white(0.09)))
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(IslandStyle.white(0.08), lineWidth: 1))
                    }
                }
            }
            if !actions.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(actions, id: \.self) { action in
                            fileActionPill(action)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private func fileActionPill(_ action: IslandFileActions.Action) -> some View {
        switch action {
        case .onePDF:
            IslandQuickPill(symbol: "doc.richtext", title: T("Make one PDF", table: "App")) {
                island.makePDF()
            }
            .help(T("Make one PDF from these files, right here on your Mac", table: "App"))
        case .explain:
            IslandQuickPill(title: T("Explain this", table: "Island")) {
                island.sendQuickPrompt(T("Explain what this is about in plain language.", table: "Island"))
            }
        case .deadlines:
            IslandQuickPill(title: T("Find deadlines", table: "Island")) {
                island.sendQuickPrompt(T("Find any deadlines, dates, or action items in this.", table: "Island"))
            }
        case .summarize:
            IslandQuickPill(title: T("Summarize", table: "Island")) {
                island.sendQuickPrompt(T("Summarize the key points briefly.", table: "Island"))
            }
        case .draftReply:
            IslandQuickPill(title: T("Draft a reply", table: "Island")) {
                island.sendQuickPrompt(T("Draft a polite reply to this mail.", table: "Island"))
            }
        }
    }

    /// The quick question; it takes what the AI badge and "Open Pippa" leave. It says whether the question goes on with a
    /// recent conversation (`Island.followUp`); the pencil beside it starts a new one instead.
    private var field: some View {
        // While she answers the chain above says so; the field only waits for the next question.
        let selected = selection.offered != nil
        let followUp = chat.isAnswering || selected ? nil : island.followUp
        let prompt = chat.isAnswering ? T("Next question…", table: "Island")
            : selected ? T("Or say what to do with it…", table: "Island")
            // Which conversation it goes on with is right above: its answer, or the recent row on the empty island.
            : followUp != nil ? T("Follow up…", table: "Island") : T("Ask Pippa…", table: "App")
        // Everything that belongs to the words stands inside the well: beside it, the buttons left no room for the
        // placeholder while she works.
        return HStack(spacing: 0) {
            TextField(prompt, text: $chat.draft, prompt: Text(prompt).foregroundStyle(IslandStyle.white(IslandStyle.secondary)))
                .textFieldStyle(.plain)
                .font(IslandStyle.body)
                .foregroundStyle(IslandStyle.white(IslandStyle.primary))
                .focused($fieldFocused)
                .onSubmit { island.send() }
                // ↑ in the empty field goes on with the recent conversation shown above it, as a shell recalls the last line.
                .onKeyPress(.upArrow) {
                    guard chat.draft.isEmpty, followUp == nil, !selected, !chat.isAnswering, let recent else { return .ignored }
                    island.continueConversation(recent.id)
                    return .handled
                }
                .padding(.trailing, 4)
            if followUp != nil { IslandNewConversationButton(island: island).transition(.opacity) }
            micButton
            if showsStopInIsland || showsSendInIsland {
                sendOrStopButton.transition(.scale(scale: 0.85).combined(with: .opacity))
            }
        }
        .padding(.leading, 12).padding(.trailing, 2)
        .frame(height: IslandStyle.fieldHeight)
        .background(RoundedRectangle(cornerRadius: IslandStyle.wellRadius, style: .continuous).fill(IslandStyle.white(0.1)))
        .overlay {
            if voice.isListening {
                RoundedRectangle(cornerRadius: IslandStyle.wellRadius, style: .continuous)
                    .strokeBorder(IslandStyle.bad.opacity(0.45), lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
    }
}

/// Deterministic smart action pills for files attached in Pippa Island (max 3; `One PDF` works even before AI setup).
enum IslandFileActions {
    enum Action: Hashable {
        case onePDF
        case explain
        case deadlines
        case summarize
        case draftReply
    }

    static func actions(for urls: [URL], canMakePDF: Bool, isMakingPDF: Bool, canAnswer: Bool) -> [Action] {
        guard !urls.isEmpty else { return [] }
        var result: [Action] = []
        if canMakePDF && !isMakingPDF {
            result.append(.onePDF)
        }
        guard canAnswer else { return result }
        let extensions = Set(urls.map { $0.pathExtension.lowercased() })
        let hasEmail = extensions.contains("eml") || extensions.contains("emlx")
        let candidates: [Action] = hasEmail
            ? [.summarize, .deadlines, .draftReply]
            : [.explain, .deadlines, .summarize]
        for action in candidates where result.count < 3 {
            result.append(action)
        }
        return result
    }
}

/// Compact non-focus-stealing capsule pill for glanceable quick actions and file actions inside Pippa Island.
struct IslandQuickPill: View {
    var symbol: String? = nil
    let title: String
    let action: () -> Void
    private let hoverState = State(initialValue: false)

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 10.5, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .lineLimit(1)
            }
            .foregroundStyle(IslandStyle.white(IslandStyle.primary))
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(Capsule().fill(IslandStyle.white(hoverState.wrappedValue ? 0.16 : 0.10)))
            .contentShape(Capsule())
            .fixedSize()
        }
        .buttonStyle(.plain)
        .onHover { hoverState.wrappedValue = $0 }
    }
}

/// Inline finished `One PDF` card inside Pippa Island: draggable straight out of the notch into Finder, Mail or Safari.
private struct IslandPreparedPDFCard: View {
    let card: PreparedFilesCard
    let canAsk: Bool
    let onAsk: (URL) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: IslandStyle.buttonGap) {
            ForEach(card.files, id: \.self) { file in
                VStack(alignment: .leading, spacing: IslandStyle.buttonGap) {
                    HStack(spacing: 10) {
                        NativeFileThumbnail(url: file, size: CGSize(width: 40, height: 50))
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(IslandStyle.white(0.14), lineWidth: 1))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: file.lastPathComponent)
                                .font(IslandStyle.title)
                                .foregroundStyle(IslandStyle.white(IslandStyle.primary))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text(T("%lld pages · %@", table: "App", card.pageCount,
                                   ByteCountFormatter.string(fromByteCount: card.totalBytes, countStyle: .file)))
                                .font(IslandStyle.small)
                                .foregroundStyle(IslandStyle.white(IslandStyle.secondary))
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.up.right.square")
                                    .font(.system(size: 10, weight: .medium))
                                Text(T("Drag out to share", table: "Island"))
                                    .font(IslandStyle.caption)
                            }
                            .foregroundStyle(IslandStyle.white(IslandStyle.faint(IslandStyle.tertiary + 0.14)))
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: IslandStyle.wellRadius, style: .continuous).fill(IslandStyle.white(0.08)))
                    .overlay(RoundedRectangle(cornerRadius: IslandStyle.wellRadius, style: .continuous).strokeBorder(IslandStyle.white(0.10), lineWidth: 1))
                    .contentShape(RoundedRectangle(cornerRadius: IslandStyle.wellRadius, style: .continuous))
                    .draggable(file)
                    .accessibilityElement(children: .combine)

                    HStack(spacing: IslandStyle.buttonGap) {
                        Button(T("Open", table: "App")) { NSWorkspace.shared.open(file) }
                            .buttonStyle(IslandButtonStyle(prominent: true))
                        Button(T("Show in Finder", table: "App")) {
                            NSWorkspace.shared.activateFileViewerSelecting([file])
                        }
                        .buttonStyle(IslandButtonStyle())
                        if canAsk {
                            Button(T("Ask about this", table: "Island")) { onAsk(file) }
                                .buttonStyle(IslandButtonStyle())
                        }
                        Spacer(minLength: 0)
                    }
                }
            }
        }
    }
}

/// Isolated 5-bar audio-reactive waveform for on-device dictation (static symbol under Reduce Motion).
private struct IslandVoiceBars: View {
    @ObservedObject var meter: VoiceAudioLevels
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if reduceMotion {
            Image(systemName: "waveform")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(IslandStyle.bad)
                .frame(width: 20, height: 14)
                .accessibilityHidden(true)
        } else {
            let levels = meter.bars
            HStack(spacing: 2) {
                ForEach(0..<5, id: \.self) { index in
                    let level = index < levels.count ? min(max(levels[index], 0), 1) : 0.12
                    Capsule()
                        .fill(IslandStyle.bad)
                        .frame(width: 2.5, height: 4 + level * 10)
                }
            }
            .frame(height: 14, alignment: .center)
            .animation(Theme.Curve.level, value: levels)
            .accessibilityHidden(true)
        }
    }
}

/// What tasks ended with or ask, all in one card. Answers are given on the page, where the whole question stands.
struct IslandTasksCard: View {
    @ObservedObject var engine: TaskEngine

    var body: some View {
        VStack(alignment: .leading, spacing: IslandStyle.buttonGap) {
            Text(T("Tasks", table: "Tasks")).font(IslandStyle.caption.weight(.semibold)).foregroundStyle(IslandStyle.accent)
            ForEach(engine.news.prefix(3)) { item in
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.task.title).font(IslandStyle.title).foregroundStyle(IslandStyle.white(IslandStyle.primary))
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    Text(item.latest?.question?.title ?? item.latest?.result.map(AnswerExport.plain) ?? "")
                        .font(IslandStyle.small).foregroundStyle(IslandStyle.white(IslandStyle.secondary))
                        .lineLimit(engine.news.count > 1 ? 2 : 6).fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
            HStack(spacing: IslandStyle.buttonGap) {
                Button(T("Show", table: "Tasks")) { engine.show() }.buttonStyle(IslandButtonStyle(prominent: true))
                Button(T("Later", table: "Island")) { Task { await engine.saw(engine.news.compactMap(\.latest?.id)) } }.buttonStyle(IslandButtonStyle())
                Spacer(minLength: 0)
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
                    muteButton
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
            HStack(spacing: IslandStyle.buttonGap) {
                mainButtons
                Spacer(minLength: 0)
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
        Button { coordinator.muteKind(matter.kind, dismissing: matter) } label: {
            HStack(spacing: 4) {
                Image(systemName: "bell.slash")
                    .font(.system(size: 10, weight: .medium))
                Text(T("Mute", table: "Island"))
                    .font(IslandStyle.caption.weight(.medium))
            }
            .foregroundStyle(IslandStyle.white(IslandStyle.secondary))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 7)
            .frame(height: 20)
            .background(Capsule().fill(IslandStyle.white(0.08)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(T("Mute this kind", table: "Island"))
        .accessibilityLabel(T("Mute this kind", table: "Island"))
    }

    /// More than this one is waiting: the way to all of them.
    private var othersWaiting: Bool { coordinator.openMatters.count > 1 }

    private var kindLabel: String {
        switch matter.kind {
        case .morningBrief: T("Morning overview", table: "Island")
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

/// The words she writes right now. New words redraw neither the chat nor the island (`LiveWords`): only this follows them.
struct IslandLiveTail: View {
    private let words: LiveWords
    private let grew: State<AnyPublisher<Void, Never>>
    private let tailState: State<String?>

    init(words: LiveWords) {
        self.words = words
        grew = State(initialValue: words.grew.throttle(for: .milliseconds(120), scheduler: DispatchQueue.main, latest: true).eraseToAnyPublisher())
        tailState = State(initialValue: IslandChain.tail(words.read()))
    }

    var body: some View {
        VStack(spacing: 0) { if let tail = tailState.wrappedValue { IslandAnswerTail(text: tail) } }
            .onReceive(grew.wrappedValue) { tailState.wrappedValue = IslandChain.tail(words.read()) }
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
        let limit = Self.threeLines
        Text(text)
            .foregroundStyle(IslandStyle.white(IslandStyle.secondary + 0.1))
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: Bool.self) { $0.size.height > limit + 0.5 } action: { overflowsState.wrappedValue = $0 }
            .frame(maxHeight: limit, alignment: .bottom)
            .clipped()
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 8)
                    Color.black
                }
                // An answer that fits has nothing above it to fade.
                .padding(.top, overflowsState.wrappedValue ? 0 : -8)
            }
            .animation(reduceMotion ? nil : IslandStyle.fade, value: text)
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
                .accessibilityLabel(T("Done", table: "Answers"))
        case .running:
            SpinRing(size: 11, lineWidth: 1.5, color: IslandStyle.accent)
        case .failed:
            Image(systemName: "exclamationmark").font(.system(size: 8, weight: .bold)).foregroundStyle(IslandStyle.bad)
                .frame(width: 12, height: 12).background(Circle().fill(IslandStyle.bad.opacity(0.16)))
                .accessibilityLabel(T("Did not work", table: "Answers"))
        case .thinking, .writing:
            // Not her mark or her handwriting: the header above already shows them, once is enough.
            Image(systemName: "ellipsis").font(.system(size: 10, weight: .bold))
                .foregroundStyle(IslandStyle.accent)
                .symbolEffect(.variableColor.iterative, options: .repeating, isActive: !Theme.reduceMotion)
                .accessibilityHidden(true)
        }
    }
}
