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
    @FocusState private var focused: Bool
    @Environment(\.openRoutineEditor) private var openRoutineEditor
    /// The Photos picker for one picture (attached locally in local/Mac-access mode, or OCR-reviewed in restricted online mode).
    private let pickingPhoto = State(initialValue: false)
    private let pickedPhoto = State<PhotosPickerItem?>(initialValue: nil)
    /// Cached routine detection updated once per draft/answering change so `body` never re-runs regexes repeatedly.
    private let offersRoutineState = State(initialValue: false)
    /// Dismissed draft text for the contextual routine bar so dismissing stays dismissed until the user changes it.
    private let dismissedRoutineDraftState = State<String?>(initialValue: nil)
    /// Whether the active online AI has verified Mac access (resolved off-main).
    private let resolvedMacAccessState = State(initialValue: false)

    /// How far the drawer reaches under the body.
    private let tuck: CGFloat = 16

    private var hasContent: Bool {
        !(chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && chat.attachments.isEmpty)
    }
    private var canSend: Bool { setup.canAnswer && !chat.isAnswering && hasContent }
    /// Another conversation answers: Send lets this message wait and go out afterwards (`ChatModel.canQueueHere`).
    private var canQueue: Bool { setup.canAnswer && chat.canQueueHere }
    /// A follow-up for the answer running here (`ChatModel.canSteerHere`): typed words, nothing attached.
    private var canSteer: Bool { chat.canSteerHere && !chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var isRestrictedOnline: Bool {
        settingsModel.inferenceSettings.usesOnlineAI && !resolvedMacAccessState.wrappedValue
    }
    private var visibleFrontApp: String? {
        guard !isRestrictedOnline,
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
        .frame(maxWidth: Layout.column)
        .padding(.horizontal, Layout.gutter).padding(.top, Space.s).padding(.bottom, Space.xl)
        .frame(maxWidth: .infinity)
        .onAppear {
            focused = true
            updateOffersRoutine()
        }
        .onChange(of: focusTrigger) { _, _ in focused = true }
        .onChange(of: chat.isAnswering) { _, _ in updateOffersRoutine() }
        .task(id: settingsModel.inferenceSettings) { await resolveMacAccess() }
        .photosPicker(isPresented: pickingPhoto.projectedValue, selection: pickedPhoto.projectedValue, matching: .images,
                      preferredItemEncoding: .compatible)
        .onChange(of: pickedPhoto.wrappedValue) { _, item in
            guard let item else { return }
            pickedPhoto.wrappedValue = nil
            handlePickedPhoto(item)
        }
    }

    private func resolveMacAccess() async {
        let current = settingsModel.inferenceSettings
        guard current.usesOnlineAI else {
            resolvedMacAccessState.wrappedValue = false
            return
        }
        let active = await Task.detached { ShareDestination.active(current) }.value
        guard !Task.isCancelled, settingsModel.inferenceSettings == current else { return }
        resolvedMacAccessState.wrappedValue = current.allowsMacAccess(active)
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
                return !current.allowsMacAccess(active)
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
        HStack(spacing: Space.m) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Space.s) {
                    ForEach(chat.attachments, id: \.self) { url in
                        Chip(url: url) {
                            withAnimation(Theme.leave) { chat.attachments.removeAll { $0 == url } }
                        }
                    }
                }
            }
            if chat.canMakePDF && !chat.isMakingPDF {
                ActionPill(title: T("One PDF", table: "App"), primary: true) { chat.makePDF() }
                    .help(T("Make one PDF from these files, right here on your Mac", table: "App"))
            }
        }
        .padding(.horizontal, Space.ml).padding(.top, Space.ml).padding(.bottom, Space.ml + tuck)
        .drawerSurface(UnevenRoundedRectangle(topLeadingRadius: Radius.panel, bottomLeadingRadius: Radius.chat,
                                              bottomTrailingRadius: Radius.chat, topTrailingRadius: Radius.panel,
                                              style: .continuous))
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: Space.ml) {
            if chat.review == nil, let parked = chat.parkedReview { parkedRow(parked) }
            if let queued = chat.queuedHere { queuedRow(queued).transition(.opacity) }
            if let frontApp = visibleFrontApp { frontAppChip(frontApp).transition(.opacity) }
            TextField(setup.canAnswer ? T("Ask Pippa…", table: "App") : T("Drop photos or PDFs for One PDF, or set up an AI above…", table: "App"),
                      text: $chat.draft, axis: .vertical)
                .textFieldStyle(.plain).font(Typo.body).lineSpacing(4).lineLimit(1...10)
                .focused($focused)
                .onChange(of: chat.draft) { _, text in
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        PiSession.shared.prewarmForInput()
                    } else if dismissedRoutineDraftState.wrappedValue != nil {
                        dismissedRoutineDraftState.wrappedValue = nil
                    }
                    updateOffersRoutine()
                }
                .onSubmit { if canSend || canQueue { chat.send() } else if canSteer { chat.steer() } }
                .padding(.horizontal, Space.xs)
            if let problem = chat.problem {
                Text(problem).font(Typo.footnote).foregroundStyle(Theme.need).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Space.xs)
            }
            if voice.state != .idle { voiceRow.transition(.opacity) }
            HStack(spacing: Space.m) {
                addButton
                Spacer(minLength: Space.m)
                if let recipient = chat.handoffDestination, hasContent {
                    askOnlineButton(recipient).transition(.opacity)
                }
                micButton
                if canSteer { steerButton.transition(.scale.combined(with: .opacity)) }
                sendButton
            }
        }
        .padding(.horizontal, Space.ml).padding(.top, 13).padding(.bottom, Space.ml)
        .glass(Radius.chat, lifted: focused)
        .animation(Theme.quick, value: focused)
        .animation(Theme.quick, value: canSteer)
        .animation(Theme.quick, value: visibleFrontApp)
        .animation(Theme.quick, value: chat.queuedHere)
        .animation(Theme.quick, value: voice.state)
    }

    private func frontAppChip(_ app: String) -> some View {
        HStack(spacing: Space.xs) {
            Image(systemName: "macwindow")
                .font(Typo.caption)
                .foregroundStyle(Theme.ink3)
                .accessibilityHidden(true)
            Text(T("Looking at %@", table: "App", app))
                .font(Typo.caption.weight(.medium))
                .foregroundStyle(Theme.ink2)
                .lineLimit(1)
            Button {
                withAnimation(Theme.leave) { chat.frontApp = nil }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Theme.ink3)
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(T("Remove", table: "App"))
            .accessibilityLabel(T("Remove", table: "App"))
        }
        .padding(.leading, Space.m).padding(.trailing, Space.xs)
        .frame(height: 22)
        .background(Theme.fill2, in: Capsule())
        .padding(.horizontal, Space.xs)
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
                Button(T("Cancel", table: "App")) { voice.cancel() }.controlSize(.small)
            case .listening:
                Circle().fill(Theme.bad).frame(width: 8, height: 8).accessibilityHidden(true)
                Text(T("Listening on this Mac…", table: "App")).foregroundStyle(Theme.ink)
                Spacer(minLength: Space.m)
                Button(T("Cancel", table: "App")) { voice.cancel() }
                    .controlSize(.small)
                    .help(T("Drop the dictated words", table: "App"))
                Button(T("Done", table: "Views")) { voice.stop() }
                    .controlSize(.small)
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
            Button(T("Cancel", table: "App")) { chat.cancelQueued(in: queued.conversationID) }
                .controlSize(.small)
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
        let serviceName = Self.serviceName(for: parked.plan.destination)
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
        let photoBlocked = isRestrictedOnline && rules.photos != .ask
        return Menu {
            Button(T("Files from Finder…", table: "App")) { addFiles() }
            Button(photoBlocked ? T("%@ (only on this Mac)", table: "App", photoTitle) : photoTitle) {
                pickingPhoto.wrappedValue = true
            }
            .disabled(photoBlocked)
            if showsOnlineExcerpts {
                Divider()
                if !settings.usesOnlineAI, let recipient = chat.handoffDestination {
                    Text(T("For one question to %@", table: "App", Self.serviceName(for: recipient)))
                }
                shareItem(T("Selected Email in Mail", table: "App"), .mail, rules)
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
        let serviceName = Self.serviceName(for: recipient)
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

    private static func serviceName(for destination: ShareDestination) -> String {
        if destination.key.hasPrefix("pi|") {
            let parts = destination.key.split(separator: "|")
            if parts.count >= 2 {
                return OnlineServiceNames.displayName(for: String(parts[1]), fallback: destination.provider)
            }
        }
        return OnlineServiceNames.displayName(for: destination.provider, fallback: destination.provider)
    }

    /// One 32 pt circle in one place: Send (the accent as soon as there is something to send, quiet grey before), or
    /// Stop while the answer here runs, a quiet disc with a square inside a turning ring. The symbol turns into the other.
    private var sendButton: some View {
        // Stop for the answer here, or for the PDF being made here while nothing is typed.
        let stops = chat.isAnsweringHere || (chat.isMakingPDFHere && !hasContent)
        let sends = canSend || canQueue
        let fill = !stops && sends ? Theme.accentFill : nil
        return Button { stops ? chat.stop() : chat.send() } label: {
            Image(systemName: stops ? "stop.fill" : "arrow.up")
                .font(stops ? Typo.caption.weight(.bold) : Typo.callout.weight(.bold))
                .foregroundStyle(stops ? Theme.ink : sends ? Color.white : Theme.ink3)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 32, height: 32)
                .glassCircle(tint: fill, fallback: fill ?? Theme.sendDisabled)
                // While the answer runs, a thin accent ring turns around Stop: this is the button that ends it.
                .overlay { if stops { StopRing().transition(.opacity) } }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(stops ? KeyboardShortcut(".", modifiers: .command) : KeyboardShortcut(.return, modifiers: .command))
        .disabled(!stops && !sends)
        .animation(Theme.quick, value: sends)
        .animation(Theme.quick, value: stops)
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
        .keyboardShortcut(.return, modifiers: .command)
        .help(T("Send while Pippa works", table: "App") + " (⌘↩)")
        .accessibilityLabel(T("Send while Pippa works", table: "App"))
    }

    private func addFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        guard panel.runModal() == .OK else { return }
        for url in panel.urls where !chat.attachments.contains(url) { chat.attachments.append(url) }
    }
}

/// The ring around Stop: an accent arc that turns once every 1.4 s, with Reduce Motion a still one. It reads the time
/// from a timeline instead of starting a repeating animation, which would carry over into the layout of the
/// conversation that appears with it.
private struct StopRing: View {
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: Theme.reduceMotion)) { context in
            let turn = Theme.reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.4) / 1.4
            ZStack {
                Circle().stroke(Theme.accent.opacity(0.22), lineWidth: 1.5)
                Circle().trim(from: 0, to: 0.3)
                    .stroke(Theme.accent, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                    .rotationEffect(.degrees(turn * 360 - 90))
            }
        }
        .frame(width: 37, height: 37)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Which AI answers: on this Mac, or the online one chosen in Settings. A click opens Settings.
struct AIBadge: View {
    @ObservedObject var setup: SetupModel

    var body: some View {
        Button { SettingsWindow.shared.show(.ai) } label: {
            HStack(spacing: Space.xs) {
                if case .preparing = setup.state, !setup.usesOnlineAI { ProgressView().controlSize(.mini) }
                else { Image(systemName: Self.symbol(setup)).font(Typo.caption.weight(.medium)) }
                Text(Self.label(setup)).lineLimit(1)
            }
            .font(Typo.caption.weight(.medium)).foregroundStyle(Theme.ink2)
            .padding(.horizontal, 9).frame(height: 24)
            .background(Theme.rowHover, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(T("Change in Settings", table: "App"))
    }

    /// A laptop for this Mac, a cloud for an online AI; the island's badge uses the same.
    @MainActor static func symbol(_ setup: SetupModel) -> String { setup.usesOnlineAI ? "cloud" : "laptopcomputer" }

    /// Which AI answers: on this Mac, or the familiar online service name (ChatGPT, Claude, Google Gemini).
    @MainActor static func label(_ setup: SetupModel) -> String {
        let settings = SettingsModel.shared.inferenceSettings
        if settings.usesOnlineAI { return OnlineServiceNames.activeLabel(for: settings) }
        switch setup.state {
        case .ready: return T("On this Mac", table: "App")
        case .preparing: return T("Getting ready…", table: "App")
        case .downloading: return T("Loading AI…", table: "App")
        default: return T("Not set up", table: "App")
        }
    }
}

/// A file attached to the next question, in the composer's drawer.
private struct Chip: View {
    var url: URL
    var remove: () -> Void

    var body: some View {
        HStack(spacing: Space.s) {
            NativeFilePreviewButton(url: url) {
                HStack(spacing: Space.s) {
                    NativeFileThumbnail(url: url, size: CGSize(width: 42, height: 42))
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
        .padding(.leading, Space.xs).padding(.trailing, Space.xs).padding(.vertical, Space.xs)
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
