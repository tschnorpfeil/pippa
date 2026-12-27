import AppKit
import PhotosUI
import PippaCore
import SwiftUI

/// Where the person asks: one floating body (the words on top, a footer row below; Liquid Glass from macOS 26) and,
/// with files attached, a drawer tucked behind its top edge that holds them.
struct Composer: View {
    @ObservedObject var chat: ChatModel
    @ObservedObject var setup: SetupModel
    /// Dictation into the field, started only by the microphone button.
    @ObservedObject var voice: VoiceInputModel = .shared
    /// Incrementing this from a parent view (e.g. Welcome task cards) focuses the text field.
    var focusTrigger: Int = 0
    @ObservedObject private var settingsModel = SettingsModel.shared
    @ObservedObject private var approvals = Approvals.shared
    /// The list for "@" and "/".
    @ObservedObject private var menu = ComposerMenu.shared
    /// Where the field stands in the window: the list opens where there is room.
    private let topState = State<CGFloat>(initialValue: 0)
    /// The height the question needs; the field follows it calmly.
    private let fieldHeightState = State<CGFloat?>(initialValue: nil)
    @FocusState private var focused: Bool
    @Environment(\.openRoutineEditor) private var openRoutineEditor
    @Environment(\.underPalette) private var underPalette
    /// The Photos picker for one picture (attached locally in local/Mac-access mode, or OCR-reviewed in restricted online mode).
    private let pickingPhoto = State(initialValue: false)
    private let pickedPhoto = State<PhotosPickerItem?>(initialValue: nil)
    /// Cached routine detection updated once per draft/answering change so `body` never re-runs regexes repeatedly.
    private let offersRoutineState = State(initialValue: false)
    /// Dismissed draft text for the contextual routine bar so dismissing stays dismissed until the user changes it.
    private let dismissedRoutineDraftState = State<String?>(initialValue: nil)

    /// How far the drawer reaches under the body.
    private let tuck: CGFloat = 16

    private var hasContent: Bool {
        var input = chat.composer
        // Not shown there and not sent (`ComposerChips`).
        if settingsModel.isRestrictedOnline { input.context.skill = nil }
        return !input.isEmpty
    }
    private var canSend: Bool { setup.canAnswer && !chat.isAnswering && hasContent }
    /// Another conversation answers: Send lets this message wait and go out afterwards (`ChatModel.canQueueHere`).
    private var canQueue: Bool { setup.canAnswer && chat.canQueueHere }
    /// A follow-up for the answer running here (`ChatModel.canSteerHere`): typed words, nothing attached.
    private var canSteer: Bool { chat.canSteerHere && !chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var visibleFrontApp: String? {
        guard !settingsModel.isRestrictedOnline,
              let app = chat.frontApp?.trimmingCharacters(in: .whitespacesAndNewlines),
              !app.isEmpty else { return nil }
        return app
    }
    private var showsRoutineBar: Bool {
        offersRoutine && dismissedRoutineDraftState.wrappedValue != chat.draft
    }

    var body: some View {
        VStack(spacing: 0) {
            if showsRoutineBar {
                routineBar
                    .padding(.bottom, Space.s)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else {
                LearnedRoutineBar(chat: chat)
            }
            if !chat.attachments.isEmpty {
                drawer
                    .padding(.bottom, -tuck)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            card.zIndex(1)
        }
        .animation(Theme.arrive, value: chat.attachments.isEmpty)
        .animation(Theme.arrive, value: showsRoutineBar)
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { topState.wrappedValue = $0 }
        .overlay(alignment: opensUp ? .top : .bottom) { menuList }
        .frame(maxWidth: Layout.column)
        .padding(.horizontal, Layout.gutter).padding(.top, Space.s).padding(.bottom, Space.xl)
        .frame(maxWidth: .infinity)
        .onAppear {
            focused = true
            updateOffersRoutine()
        }
        .onChange(of: chat.composerFocus) { focused = true }
        .onChange(of: focused) { _, on in
            chat.composerHasKeyboard = on
            if !on { menu.close() }
        }
        .onChange(of: menu.cursor) { _, cursor in if let cursor { place(cursor) } }
        .onDisappear { menu.close() }
        .onChange(of: focusTrigger) { _, _ in focused = true }
        .onChange(of: chat.isAnswering) { _, _ in updateOffersRoutine() }
        .photosPicker(isPresented: pickingPhoto.projectedValue, selection: pickedPhoto.projectedValue, matching: .images,
                      preferredItemEncoding: .compatible)
        .onChange(of: pickedPhoto.wrappedValue) { _, item in
            guard let item else { return }
            pickedPhoto.wrappedValue = nil
            handlePickedPhoto(item)
        }
    }

    private func handlePickedPhoto(_ item: PhotosPickerItem) {
        let type = item.supportedContentTypes.first
        let originConversationID = chat.currentID
        Task {
            let data = try? await item.loadTransferable(type: Data.self)
            guard !Task.isCancelled, chat.currentID == originConversationID, !chat.isAnswering else { return }
            let restricted = await isCurrentlyRestrictedOnline()
            guard !Task.isCancelled, chat.currentID == originConversationID, !chat.isAnswering else { return }
            if restricted {
                chat.sharePhoto(type: type) { data }
            } else if let data, !data.isEmpty {
                let ext = type?.preferredFilenameExtension ?? "jpg"
                let base = T("Photo", table: "App")
                await chat.attachLocalPhotoData(data, suggestedName: "\(base).\(ext)")
            } else {
                chat.problem = T("Pippa couldn’t read this photo.", table: "App")
            }
        }
    }

    private func isCurrentlyRestrictedOnline() async -> Bool {
        while true {
            let current = settingsModel.inferenceSettings
            guard current.usesOnlineAI else { return false }
            let active = await Task.detached { ShareDestination.active(current) }.value
            if Task.isCancelled { return true }
            if settingsModel.inferenceSettings == current {
                return current.isRestrictedOnline(active)
            }
        }
    }

    private var routineBar: some View {
        HStack(spacing: Space.m) {
            Image(systemName: "repeat")
                .font(Typo.caption.weight(.semibold))
                .foregroundStyle(Theme.accent)
                .accessibilityHidden(true)
            Text(T("Want Pippa to do this regularly?", table: "App"))
                .font(Typo.footnote)
                .foregroundStyle(Theme.ink2)
                .lineLimit(1)
            Spacer(minLength: Space.s)
            ActionPill(title: T("Save as routine…", table: "App")) {
                openRoutineEditor(.fromText(chat.draft))
            }
            .help(T("Let Pippa do this regularly and place the result in For You", table: "App"))
            Button {
                withAnimation(Theme.leave) { dismissedRoutineDraftState.wrappedValue = chat.draft }
            } label: {
                Image(systemName: "xmark")
                    .font(Typo.caption.weight(.bold)).imageScale(.small)
                    .foregroundStyle(Theme.ink3)
                    .frame(width: 22, height: 22).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(T("Close", table: "App"))
            .accessibilityLabel(T("Close", table: "App"))
        }
        .padding(.horizontal, Space.l)
        .padding(.vertical, Space.s)
        .background(Theme.fill, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                .strokeBorder(Theme.hairline, lineWidth: 1)
        }
        .accessibilityElement(children: .contain)
    }

    private var drawer: some View {
        AttachmentStrip(chat: chat)
        .padding(.horizontal, Space.ml).padding(.top, Space.ml).padding(.bottom, Space.ml + tuck)
        .drawerSurface(UnevenRoundedRectangle(topLeadingRadius: Radius.panel, bottomLeadingRadius: Radius.chat,
                                              bottomTrailingRadius: Radius.chat, topTrailingRadius: Radius.panel,
                                              style: .continuous))
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: Space.ml) {
            if chat.review == nil, let parked = chat.parkedReview { parkedRow(parked) }
            if let queued = chat.queuedHere { queuedRow(queued).transition(.opacity) }
            ComposerChips(chat: chat, frontApp: visibleFrontApp, showsSkill: !settingsModel.isRestrictedOnline).transition(.opacity)
            TextField(setup.canAnswer ? T("Ask Pippa…", table: "App") : T("Drop photos or PDFs for One PDF, or set up an AI above…", table: "App"),
                      text: $chat.draft, axis: .vertical)
                .textFieldStyle(.plain).font(Typo.body).lineSpacing(4).lineLimit(1...10)
                .focused($focused)
                .pickKeys(active: menu.isOpen, step: menu.step, run: { _ in returnPressed() }, close: menu.dismiss)
                .onKeyPress(.upArrow) { recallLastQuestion() }
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    withAnimation(fieldHeightState.wrappedValue == nil ? nil : Theme.press) { fieldHeightState.wrappedValue = height }
                }
                .frame(height: fieldHeightState.wrappedValue, alignment: .top).clipped()
                .onChange(of: chat.draft) { _, text in
                    if focused { menu.update(text, cursor: Self.typing(in: text)) } else { menu.close() }
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        PiSession.shared.prewarmForInput()
                    } else if dismissedRoutineDraftState.wrappedValue != nil {
                        dismissedRoutineDraftState.wrappedValue = nil
                    }
                    updateOffersRoutine()
                }
                .onSubmit(returnPressed)
                .padding(.horizontal, Space.xs)
            if let problem = chat.problem {
                Text(problem).font(Typo.footnote).foregroundStyle(Theme.need).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Space.xs)
            }
            if voice.state != .idle { voiceRow.transition(.opacity) }
            ViewThatFits(in: .horizontal) {
                footer(compact: false)
                footer(compact: true)
            }
        }
        .padding(.horizontal, Space.ml).padding(.top, 13).padding(.bottom, Space.ml)
        .background { returnShortcut }
        .glass(Radius.chat, lifted: focused)
        .animation(Theme.quick, value: focused)
        .animation(Theme.quick, value: canSteer)
        .animation(Theme.quick, value: visibleFrontApp)
        .animation(Theme.arrive, value: chat.along)
        .animation(Theme.quick, value: chat.queuedHere)
        .animation(Theme.quick, value: voice.state)
    }

    /// When it gets tight the Mac access keeps its lock only, so the AI's name stays readable.
    private func footer(compact: Bool) -> some View {
        HStack(spacing: Space.m) {
            addButton
            AIPickerButton(setup: setup)
            if settingsModel.inferenceSettings.usesOnlineAI {
                macAccessButton(compact: compact)
            }
            Spacer(minLength: Space.m)
            if let recipient = chat.handoffDestination, hasContent {
                askOnlineButton(recipient).transition(.opacity)
            }
            micButton
            if canSteer { steerButton.transition(.scale.combined(with: .opacity)) }
            sendButton
        }
    }

    // MARK: The list for "@" and "/"

    /// Room above the field, under the window's bar.
    private var room: CGFloat { topState.wrappedValue - 60 }
    private var opensUp: Bool { room >= 200 }

    @ViewBuilder private var menuList: some View {
        if menu.isOpen {
            // Without a height of its own it grows away from the field, up or down.
            ComposerMenuView(menu: menu, room: opensUp ? room : 280)
                .frame(height: 0, alignment: opensUp ? .bottom : .top)
                .offset(y: opensUp ? -Space.m : Space.m)
                .transition(.opacity)
        }
    }

    /// What Return does without a list.
    private func submit() { if canSend || canQueue { chat.send() } else if canSteer { chat.steer() } }

    /// Every Return ends here: Return, ⇧Return and Enter on the keypad, through the list's keys or the field itself, and ⌘Return.
    /// It counts for what stands in the field now, not for the list of a moment ago.
    private func returnPressed() {
        menu.update(chat.draft, cursor: Self.typing(in: chat.draft))
        menu.submit(otherwise: submit)
    }

    /// ⌘Return, also while the keyboard is elsewhere in the window; there it only sends. Not on the Send button itself: a
    /// click there sends, a key in the field asks the list first.
    private var returnShortcut: some View {
        Button { focused || menu.isOpen ? returnPressed() : submit() } label: { Color.clear.frame(width: 1, height: 1) }
            .keyboardShortcut(underPalette ? nil : KeyboardShortcut(.return, modifiers: .command))
            .disabled(!(canSend || canQueue || canSteer || menu.isOpen))
            .buttonStyle(.plain).opacity(0).focusable(false).accessibilityHidden(true)
    }

    /// The field's text view while it has the keyboard: it knows where in the text the person types.
    private static func typing(in text: String) -> Int? {
        guard let view = NSTextView.typing, view.string == text else { return nil }
        return view.selectedRange().location
    }

    private func place(_ cursor: Int) {
        menu.tookCursor()
        Task {
            // The field has the new text after this update.
            try? await Task.sleep(for: .milliseconds(30))
            guard let view = NSTextView.typing, view.string == chat.draft else { return }
            view.setSelectedRange(NSRange(location: min(cursor, view.string.utf16.count), length: 0))
        }
    }

    /// ↑ in the empty field: the last question here comes back, with what went along.
    private func recallLastQuestion() -> KeyPress.Result {
        guard chat.composer.isEmpty, !chat.isAnswering, let last = chat.current?.messages.last(where: { $0.role == .user }) else { return .ignored }
        chat.edit(last)
        return .handled
    }

    /// A quiet 28 pt circle: a click starts dictating after what is typed, the next one keeps the words and stops.
    /// While it listens it turns red with a stop square, so an open microphone is never easy to miss.
    private var micButton: some View {
        let active = voice.isActive
        return Button { voice.toggle(into: chat) } label: {
            Image(systemName: active ? "stop.fill" : "mic.fill")
                .font(active ? Typo.caption.weight(.bold) : Typo.callout.weight(.semibold))
                .foregroundStyle(active ? Theme.bad : Theme.ink2)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 28, height: 28)
                .background(active ? Theme.badTint : Theme.rowHover, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled((!active && chat.isAnswering) || voice.state == .stopping)
        .help(active ? T("Stop dictation and keep the words", table: "App")
              : T("Dictate on this Mac; nothing is sent until you press Send", table: "App"))
        .accessibilityLabel(active ? T("Stop dictation", table: "App") : T("Dictate", table: "App"))
    }

    /// What the dictation does right now, with the way out: Done keeps the words, Cancel puts back what was typed.
    @ViewBuilder private var voiceRow: some View {
        HStack(spacing: Space.m) {
            switch voice.state {
            case .idle:
                EmptyView()
            case .preparing:
                ProgressView().controlSize(.mini)
                Text(T("Getting the microphone ready…", table: "App")).foregroundStyle(Theme.ink2)
                Spacer(minLength: Space.m)
                ActionPill(title: T("Cancel", table: "App")) { voice.cancel() }
            case .listening:
                Circle().fill(Theme.bad).frame(width: 8, height: 8).accessibilityHidden(true)
                Text(T("Listening on this Mac…", table: "App")).foregroundStyle(Theme.ink)
                Spacer(minLength: Space.m)
                ActionPill(title: T("Cancel", table: "App")) { voice.cancel() }
                    .help(T("Drop the dictated words", table: "App"))
                ActionPill(title: T("Done", table: "Views")) { voice.stop() }
                    .help(T("Stop dictation and keep the words", table: "App"))
            case .stopping:
                ProgressView().controlSize(.mini)
                Text(T("Writing down the last words…", table: "App")).foregroundStyle(Theme.ink2)
                Spacer(minLength: Space.m)
            case .denied:
                Image(systemName: "mic.slash").foregroundStyle(Theme.need).accessibilityHidden(true)
                Text(T("Pippa may not use the microphone.", table: "App")).foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: Space.m)
                Button(T("Open System Settings…", table: "App")) {
                    NSWorkspace.shared.open(PermissionRepairTarget.microphone.settingsURL)
                }
                .controlSize(.small)
                voiceDismiss
            case .failed(let error):
                Image(systemName: "exclamationmark.circle").foregroundStyle(Theme.need).accessibilityHidden(true)
                Text(VoiceInputModel.message(error)).foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: Space.m)
                voiceDismiss
            }
        }
        .font(Typo.footnote)
        .padding(.horizontal, Space.xs)
        .accessibilityElement(children: .contain)
    }

    private var voiceDismiss: some View {
        Button { voice.dismissError() } label: {
            Image(systemName: "xmark").font(Typo.caption.weight(.bold)).imageScale(.small).foregroundStyle(Theme.ink3)
                .frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(T("Close", table: "App"))
        .accessibilityLabel(T("Close", table: "App"))
    }

    /// The message waiting here while another conversation answers: it goes out once that answer ends, or comes back.
    private func queuedRow(_ queued: ChatModel.QueuedSend) -> some View {
        let preview = queued.text.isEmpty ? queued.files.map { URL(fileURLWithPath: $0).lastPathComponent }.joined(separator: ", ") : queued.text
        return HStack(spacing: Space.m) {
            Image(systemName: "clock").foregroundStyle(Theme.ink3).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(T("Waiting", table: "Views")).font(Typo.footnote.weight(.medium))
                Text(preview).font(Typo.caption).foregroundStyle(Theme.ink2).lineLimit(1).truncationMode(.tail)
            }
            Spacer(minLength: Space.m)
            ActionPill(title: T("Cancel", table: "App")) { chat.cancelQueued(in: queued.conversationID) }
                .help(T("Take the message back to edit it; nothing is sent", table: "App"))
        }
        .font(Typo.footnote).foregroundStyle(Theme.ink)
        .padding(.horizontal, Space.xs)
        .accessibilityElement(children: .contain)
        .help(T("Goes out when Pippa has finished the other answer", table: "App"))
    }

    /// The words ask for something regular ("every weekday at 8 …"): offer to keep it as a routine instead.
    private var offersRoutine: Bool { offersRoutineState.wrappedValue }

    private func updateOffersRoutine() {
        let next = !chat.isAnswering && RoutineNaturalLanguageParser.looksLikeRoutineRequest(chat.draft)
        if offersRoutineState.wrappedValue != next { offersRoutineState.wrappedValue = next }
    }

    private var plus: some View {
        Image(systemName: "plus").font(Typo.callout.weight(.semibold)).foregroundStyle(Theme.ink2)
            .frame(width: 28, height: 28)
            .background(Theme.rowHover, in: Circle())
            .contentShape(Circle())
    }

    /// A review cancelled or not answered in this conversation, with every edit: continue it or let it go.
    private func parkedRow(_ parked: ShareReview) -> some View {
        let serviceName = OnlineServiceNames.displayName(for: parked.plan.destination)
        return HStack(spacing: Space.m) {
            Image(systemName: "cloud").foregroundStyle(Theme.ink2).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(T("Your review for %@ is saved", table: "App", serviceName)).font(Typo.footnote.weight(.medium))
                if let problem = parked.problem {
                    Text(problem).font(Typo.caption).foregroundStyle(Theme.need).lineLimit(2)
                }
            }
            Spacer(minLength: Space.m)
            Button(T("Continue Checking…", table: "App")) { chat.resumeReview() }
                .controlSize(.small).disabled(chat.isAnswering)
                .help(T("Open the check again with your edits; nothing is sent until you press Send", table: "App"))
            Button { chat.discardParkedReview() } label: {
                Image(systemName: "xmark").font(Typo.caption.weight(.bold)).imageScale(.small).foregroundStyle(Theme.ink3)
                    .frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(T("Discard the check", table: "App"))
            .accessibilityLabel(T("Discard the check", table: "App"))
        }
        .font(Typo.footnote).foregroundStyle(Theme.ink)
        .padding(.horizontal, Space.xs)
        .accessibilityElement(children: .contain)
    }

    /// One predictable "+" menu in every mode: Finder files and Photos always available, plus reviewed Mac excerpts
    /// whenever an online AI or single-question handoff is configured.
    private var addButton: some View {
        let settings = settingsModel.inferenceSettings
        let rules = settings.sharing
        let showsOnlineExcerpts = settings.usesOnlineAI || chat.handoffDestination != nil
        let photoTitle = T("Photo from Photos…", table: "App")
        let photoBlocked = settingsModel.isRestrictedOnline && rules.photos != .ask
        return Menu {
            Button(T("Something on This Mac…", table: "Composer") + "  @") { type("@") }
            Button(T("What Pippa Can Do…", table: "Composer") + "  /") { type("/") }.disabled(!chat.draft.isEmpty)
            Divider()
            Button(T("Files from Finder…", table: "App")) { AppCommands.addFiles(to: chat) }
            Button(photoBlocked ? T("%@ (only on this Mac)", table: "App", photoTitle) : photoTitle) {
                pickingPhoto.wrappedValue = true
            }
            .disabled(photoBlocked)
            if showsOnlineExcerpts {
                Divider()
                if !settings.usesOnlineAI, let recipient = chat.handoffDestination {
                    Text(T("For one question to %@", table: "App", OnlineServiceNames.displayName(for: recipient)))
                }
                shareItem(T("Selected mail", table: "App"), .mail, rules)
                shareItem(T("Calendar, Next 7 Days", table: "App"), .calendar, rules)
                shareItem(T("Current Reminders", table: "App"), .reminders, rules)
            }
        } label: { plus }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .disabled(chat.isAnswering)
        .help(showsOnlineExcerpts
              ? T("Add files, a photo, or share something from your Mac after checking it", table: "App")
              : T("Add files or a photo", table: "App"))
        .accessibilityLabel(T("Add", table: "App"))
    }

    private func shareItem(_ title: String, _ source: SharingSource, _ rules: SourceSharing) -> some View {
        Button(rules[source] == .ask ? title : T("%@ (only on this Mac)", table: "App", title)) { chat.share(source) }
            .disabled(rules[source] != .ask)
    }

    /// While conversations stay on this Mac: one question to the online AI used before, after the review.
    private func askOnlineButton(_ recipient: ShareDestination) -> some View {
        let serviceName = OnlineServiceNames.displayName(for: recipient)
        return Button { chat.askOnline() } label: {
            Label(T("Ask %@…", table: "App", serviceName), systemImage: "cloud")
                .font(Typo.caption.weight(.medium)).foregroundStyle(Theme.ink2)
                .padding(.horizontal, 9).frame(height: 24)
                .background(Theme.rowHover, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(chat.isAnswering || !(hasContent || chat.current?.messages.isEmpty == false))
        .help(T("Check what goes to %@, then send this one question there", table: "App", serviceName))
    }

    /// One quiet shortcut to the active model’s permission, also when the sidebar is hidden.
    private func macAccessButton(compact: Bool) -> some View {
        let granted = settingsModel.hasMacAccess
        let status = granted ? T("Mac access on", table: "App") : T("Mac access off", table: "App")
        let shown = settingsModel.activeDestination == nil ? T("Checking…", table: "Settings") : status
        return Button { SettingsWindow.shared.show(.ai) } label: {
            HStack(spacing: Space.s) {
                Image(systemName: granted ? "lock.open" : "lock").accessibilityHidden(true)
                if !compact { Text(shown) }
            }
                .font(Typo.caption.weight(.medium))
                .foregroundStyle(Theme.ink2)
                .lineLimit(1)
                .frame(height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(shown + " · " + T("Change in Settings", table: "App"))
        .accessibilityLabel(shown)
    }

    /// One 32 pt circle in one place: Send (the accent as soon as there is something to send, quiet grey before), or
    /// Stop while the answer here runs, a quiet disc with a square inside a turning ring. The symbol turns into the other.
    private var sendButton: some View {
        // Stop for the answer here, or for the PDF being made here while nothing is typed.
        let stops = chat.isAnsweringHere || (chat.isMakingPDFHere && !hasContent)
        let sends = canSend || canQueue
        // With a question open she waits for the person: Stop stays, and nothing turns.
        let works = stops && !(chat.isAnsweringHere && approvals.hasOpenQuestions(in: chat.answeringID))
        let fill = !stops && sends ? Theme.accentFill : nil
        return Button { stops ? chat.stop() : chat.send() } label: {
            Image(systemName: stops ? "stop.fill" : "arrow.up")
                .font(stops ? Typo.caption.weight(.bold) : Typo.callout.weight(.bold))
                .foregroundStyle(stops ? Theme.ink : sends ? Color.white : Theme.ink3)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 32, height: 32)
                .glassCircle(tint: fill, fallback: fill ?? Theme.sendDisabled)
                // While the answer runs, a thin accent ring turns around Stop: this is the button that ends it.
                .overlay { if works { StopRing().transition(.opacity) } }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(stops && !underPalette && !menu.isOpen ? KeyboardShortcut(".", modifiers: .command) : nil)
        .disabled(!stops && !sends)
        .animation(Theme.quick, value: sends)
        .animation(Theme.quick, value: stops)
        .animation(Theme.quick, value: works)
        .help(stops ? T("Stop", table: "App") + " (⌘.)"
              : canQueue ? T("Send when Pippa has finished the other answer", table: "App") + " (↩)"
              : chat.isAnswering ? T("Pippa is still answering in another conversation.", table: "App") : T("Send", table: "App") + " (↩)")
        .accessibilityLabel(stops ? T("Stop", table: "App") : T("Send", table: "App"))
    }

    /// While the answer here runs and something is typed: Send it to Pippa as she works, beside Stop, which stays.
    private var steerButton: some View {
        Button { chat.steer() } label: {
            Image(systemName: "arrow.up")
                .font(Typo.callout.weight(.bold))
                .foregroundStyle(Color.white)
                .frame(width: 32, height: 32)
                .glassCircle(tint: Theme.accentFill, fallback: Theme.accentFill)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(T("Send while Pippa works", table: "App") + " (⌘↩)")
        .accessibilityLabel(T("Send while Pippa works", table: "App"))
    }

    /// The + menu shows the two signs; choosing one types it.
    private func type(_ sign: String) {
        focused = true
        chat.draft += (chat.draft.isEmpty || chat.draft.last?.isWhitespace == true ? "" : " ") + sign
    }
}

/// The ring around Stop: an accent arc that turns once every 1.4 s, with Reduce Motion a still one.
private struct StopRing: View {
    var body: some View {
        SpinRing(size: 37, lineWidth: 1.5, arc: 0.3, turn: 1.4)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Files and the local PDF action, shared by setup and the chat.
struct AttachmentStrip: View {
    @ObservedObject var chat: ChatModel
    var thumbnailSize: CGFloat = 42

    var body: some View {
        // Beside the files only when they all fit: the button never covers one.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Space.m) { chips; Spacer(minLength: 0); pdfButton }
            VStack(alignment: .leading, spacing: Space.s) {
                ScrollView(.horizontal, showsIndicators: false) { chips }
                pdfButton
            }
        }
    }

    private var chips: some View {
        HStack(spacing: Space.s) {
            ForEach(chat.attachments, id: \.self) { url in
                Chip(url: url, size: thumbnailSize) {
                    withAnimation(Theme.leave) { chat.attachments.removeAll { $0 == url } }
                }
            }
        }
    }

    @ViewBuilder private var pdfButton: some View {
        if chat.canMakePDF && !chat.isMakingPDF {
            ActionPill(title: T("Make one PDF", table: "App")) { chat.makePDF() }
                .help(T("Make one PDF from these files, right here on your Mac", table: "App"))
        }
    }
}

/// A file attached to the next question, in the composer's drawer.
private struct Chip: View {
    var url: URL
    var size: CGFloat
    var remove: () -> Void

    var body: some View {
        HStack(spacing: Space.s) {
            NativeFilePreviewButton(url: url) {
                HStack(spacing: Space.s) {
                    NativeFileThumbnail(url: url, size: CGSize(width: size, height: size))
                    Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                        .frame(maxWidth: 150, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            Button(action: remove) {
                Image(systemName: "xmark").font(Typo.caption.weight(.bold)).imageScale(.small).foregroundStyle(Theme.ink3)
                    .frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(T("Remove", table: "App"))
            .accessibilityLabel(T("Remove", table: "App") + ": " + url.lastPathComponent)
        }
        .font(Typo.footnote).foregroundStyle(Theme.ink)
        .padding(Space.xs)
        .background(Theme.chatCard, in: RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: Radius.row, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1) }
    }
}

private extension View {
    /// The file drawer: glass like the composer; a soft fill with a hairline in snapshots.
    @ViewBuilder func drawerSurface<S: InsettableShape>(_ shape: S) -> some View {
        if Theme.drawsGlass {
            glassEffect(.regular, in: shape)
        } else {
            background(Theme.fill, in: shape).overlay { shape.strokeBorder(Theme.hairline, lineWidth: 1) }
        }
    }
}
