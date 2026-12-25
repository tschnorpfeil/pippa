import AppKit
import PippaCore
import SwiftUI
import UniformTypeIdentifiers

/// The composer, shortcuts and the person's day when ready, setup and local PDF tools before the first download.
struct Welcome: View {
    @ObservedObject var chat: ChatModel
    @ObservedObject var setup: SetupModel
    private let today: TodayModel
    @ObservedObject private var day: DayModel
    @ObservedObject private var settingsModel = SettingsModel.shared
    private let focusTriggerState = State(initialValue: 0)

    init(chat: ChatModel, setup: SetupModel, today: TodayModel = .shared) {
        self.chat = chat; self.setup = setup; self.today = today
        day = today.day
    }

    /// First run with no AI ready yet: hide the dead composer and keep the One PDF file-drop path prominent instead.
    private var hidesComposer: Bool { setup.needsAttention && !setup.canAnswer }

    private var showsDay: Bool { day.presence != .off && !setup.needsAttention && !setup.isCheckingInitialState }

    /// Where the page starts when the day stands on it: from the window's height alone, never from what the day holds, so
    /// the greeting and the composer stay where they are while it fills in. About centred with a day of three lines.
    private static func top(in height: CGFloat) -> CGFloat { isLow(height) ? Space.l : max(Space.x4, ((height - 610) / 2).rounded()) }

    /// In a low window the greeting is one line: the next event is what somebody opens Pippa for in the morning.
    private static func isLow(_ height: CGFloat) -> Bool { height < 600 }

    private var isDownloading: Bool {
        if case .downloading = setup.state { return true }
        return false
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                Group {
                    if setup.isCheckingInitialState {
                        checkingState
                    } else {
                        mainContent(isLow: showsDay && Self.isLow(geometry.size.height))
                    }
                }
                .animation(Theme.arrive, value: setup.isCheckingInitialState)
                .padding(.top, showsDay ? Self.top(in: geometry.size.height) : Space.x4)
                .padding(.bottom, Space.x4)
                .frame(maxWidth: .infinity)
                // Center the complete introduction when there is room; shorter windows scroll naturally.
                .frame(minHeight: geometry.size.height, alignment: showsDay ? .top : .center)
            }
            .scrollIndicators(.never)
        }
        .onAppear { day.appear() }
        .onDisappear { day.disappear() }
    }

    private var checkingState: some View {
        VStack(spacing: Space.xl) {
            PippaMark(size: 64, state: .ruht)
            HStack(spacing: Space.m) {
                ProgressView().controlSize(.small)
                Text(T("Getting Pippa ready…", table: "App"))
                    .font(Typo.callout)
                    .foregroundStyle(Theme.ink2)
            }
        }
        .padding(.horizontal, Space.x4)
        .transition(.opacity)
    }

    private func mainContent(isLow: Bool) -> some View {
        VStack(spacing: isLow ? Space.l : Space.x3) {
            if isLow { smallGreeting } else { greeting }
            if setup.needsAttention {
                SetupCard(setup: setup, showsPDFHint: !hidesComposer)
                    .frame(maxWidth: Layout.cardMax)
                    .padding(.horizontal, Layout.gutter)
                    .transition(.opacity)
            }
            if hidesComposer {
                firstRunPDFCard
                    .frame(maxWidth: Layout.cardMax)
                    .padding(.horizontal, Layout.gutter)
                    .transition(.opacity)
            } else {
                Composer(chat: chat, setup: setup, focusTrigger: focusTriggerState.wrappedValue)
                    // Its list for "@" and "/" lies over what follows.
                    .zIndex(1)
            }
            if showsDay {
                DayCard(today: today)
                    .frame(maxWidth: Layout.cardMax)
                    .padding(.horizontal, Layout.gutter)
                    .transition(.opacity)
            }
            if setup.offersUpgrade {
                SetupCard(setup: setup, showsOnlineOption: false, showsPDFHint: false, postpone: setup.postponeUpgrade)
                    .frame(maxWidth: Layout.cardMax)
                    .padding(.horizontal, Layout.gutter)
                    .transition(.opacity)
            }
            if setup.canAnswer && !setup.needsAttention {
                // Keep the field in place while typing. A shortcut must never replace a draft or send its files.
                let idle = chat.composer.isEmpty && !chat.isAnswering && chat.review == nil
                // They stand below the day and come with it, so they never move away under the pointer.
                let isThere = day.presence != .on || day.day != nil
                suggestionGrid
                    .opacity(idle && isThere ? 1 : 0)
                    .allowsHitTesting(idle && isThere)
                    .accessibilityHidden(!idle || !isThere)
                    .disabled(!idle || !isThere)
                    .animation(Theme.quick, value: idle)
                    .animation(Theme.arrive, value: isThere)
            }
        }
        .animation(Theme.arrive, value: setup.needsAttention)
        .animation(Theme.arrive, value: setup.offersUpgrade)
        .animation(Theme.arrive, value: hidesComposer)
        .animation(Theme.arrive, value: chat.attachments.isEmpty)
        .animation(Theme.arrive, value: showsDay)
    }

    private var greeting: some View {
        VStack(spacing: Space.xl) {
            PippaMark(size: 64, state: .ruht)
                .arrives(true)
            VStack(spacing: Space.s) {
                Text(setup.canAnswer
                     ? T("How can I help you today?", table: "App")
                     : T("Welcome to Pippa", table: "App"))
                    .font(Typo.title).foregroundStyle(Theme.ink)
                Text(greetingSubtitle)
                    .font(Typo.callout).foregroundStyle(Theme.ink2).multilineTextAlignment(.center).lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 440)
            }
        }
        .padding(.horizontal, Space.x4)
    }

    private var smallGreeting: some View {
        HStack(spacing: Space.ml) {
            PippaMark(size: 28, state: .ruht)
            Text(T("How can I help you today?", table: "App")).font(Typo.headline).foregroundStyle(Theme.ink)
        }
        .padding(.horizontal, Space.x4)
    }

    private var greetingSubtitle: String {
        if !setup.canAnswer {
            // This Mac can't run the AI: no promise that everything happens here.
            if setup.lead == .online { return T("Help for your mail, calendar, reminders, photos, and files.", table: "App") }
            return T("Private help for your mail, calendar, reminders, photos, and files — right on this Mac.", table: "App")
        }
        if settingsModel.isRestrictedOnline {
            return T("Use + to review what you share from your Mac.", table: "App")
        }
        return T("Ask anything, or drop a letter, bill, or photos below.", table: "App")
    }

    /// Immediate One PDF drop target shown while no AI is ready yet: lets users drop or pick photos/PDFs and build
    /// one PDF right away without an inactive text field below the setup card.
    private var firstRunPDFCard: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            HStack(alignment: .center, spacing: Space.ml) {
                Image(systemName: "doc.richtext")
                    .font(Typo.body.weight(.semibold))
                    .foregroundStyle(Theme.DiscoveryTint.pdf.foreground)
                    .frame(width: 30, height: 30)
                    .background(Theme.DiscoveryTint.pdf.background, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                    .accessibilityHidden(true)
                Text(isDownloading
                     ? T("Meanwhile, drop photos or PDFs here to make one PDF.", table: "Views")
                     : T("Works right away, without any AI: drop photos or PDFs here to make one PDF.", table: "Views"))
                    .font(Typo.callout)
                    .foregroundStyle(Theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: Space.s)
                ActionPill(title: T("Pick Files…", table: "App")) { addFiles(types: [.image, .pdf]) }
            }
            if !chat.attachments.isEmpty {
                AttachmentStrip(chat: chat, thumbnailSize: 36)
                    .transition(.opacity)
            }
        }
        .padding(Space.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.fill, in: RoundedRectangle(cornerRadius: Radius.panel, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Radius.panel, style: .continuous)
                .strokeBorder(Theme.hairline, lineWidth: 1)
        }
    }

    private func addFiles(types: [UTType], prefill: String? = nil) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        if !types.isEmpty { panel.allowedContentTypes = types }
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        for url in panel.urls where !chat.attachments.contains(url) { chat.attachments.append(url) }
        if let prefill {
            chat.draft = prefill
            focusTriggerState.wrappedValue &+= 1
        }
    }

    private func askNow(_ prompt: String) {
        guard setup.canAnswer, !chat.isAnswering, chat.composer.isEmpty else { return }
        chat.suggest(prompt)
        chat.send()
    }

    /// The fixed list; with the day on the page two at most, one of them the day's own. That one asks about this Mac, so an
    /// online AI that may not read here never gets it.
    private var suggestionGrid: some View {
        let hasDay = day.presence == .on, limited = settingsModel.isRestrictedOnline, fromDay = hasDay && !limited ? day.day?.suggestion : nil
        let tasks = WelcomeTask.suggestions(sharing: limited ? settingsModel.inferenceSettings.sharing : nil,
                                            frontApp: chat.frontApp, limit: !hasDay ? WelcomeTask.limit : fromDay == nil ? 2 : 1)
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: Space.m)], spacing: Space.m) {
            if let fromDay {
                SuggestionButton(symbol: fromDay.kind == .reminders ? "checklist" : fromDay.kind == .meeting ? "person.2" : "calendar", titles: fromDay.titles) {
                    askNow(fromDay.question)
                }
            }
            ForEach(tasks, id: \.self) { suggestion($0) }
        }
        .frame(maxWidth: Layout.cardMax)
        .padding(.horizontal, Layout.gutter)
    }

    /// "…" marks the ones that need something from the person first; the others ask right away and only read.
    @ViewBuilder private func suggestion(_ task: WelcomeTask) -> some View {
        switch task {
        case .openEmail:
            SuggestionButton(symbol: "envelope.open", titles: [T("Summarize this mail", table: "App")]) {
                askNow(T("Summarize the mail I have open in Mail and tell me if anything needs a reply.", table: "Island"))
            }
        case .openPage:
            SuggestionButton(symbol: "safari", titles: [T("Summarize this page", table: "App")]) {
                askNow(T("Summarize the web page I have open in Safari.", table: "Island"))
            }
        case .unansweredEmails:
            SuggestionButton(symbol: "envelope", titles: [T("Mails to answer", table: "App")]) {
                askNow(T("Which mails still need a reply from me?", table: "App"))
            }
        case .week:
            SuggestionButton(symbol: "calendar", titles: [T("My week ahead", table: "App")]) {
                askNow(T("What’s on my calendar and reminders this week?", table: "App"))
            }
        case .explainLetter:
            SuggestionButton(symbol: "doc.text.magnifyingglass", titles: [T("Explain a letter or bill…", table: "App")]) {
                let limited = settingsModel.isRestrictedOnline
                let rules = settingsModel.inferenceSettings.sharing
                var types: [UTType] = []
                if !limited || rules.documents == .ask { types.append(.pdf) }
                if !limited || rules.photos == .ask { types.append(.image) }
                addFiles(types: types, prefill: T("Explain this document in plain words, what I need to do, and any deadlines.", table: "App"))
            }
        case .onePDF:
            SuggestionButton(symbol: "doc.richtext", titles: [T("Photos into 1 PDF…", table: "App")]) { addFiles(types: [.image, .pdf]) }
        case .politeReply:
            SuggestionButton(symbol: "square.and.pencil", titles: [T("Write a polite reply…", table: "App")]) {
                chat.draft = T("Help me write a polite reply to:", table: "App") + " "
                focusTriggerState.wrappedValue &+= 1
            }
        case .selectedEmail:
            SuggestionButton(symbol: "envelope", titles: [T("Check the mail selected in Mail…", table: "App")]) { chat.share(.mail) }
        }
    }
}

/// One quiet line: a grey symbol and what it does.
private struct SuggestionButton: View {
    var symbol: String
    /// The longest first; the first that fits on the line shows.
    var titles: [String]
    var action: () -> Void
    private let hoverState = State(initialValue: false)

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
        Button(action: action) {
            HStack(spacing: Space.m) {
                Image(systemName: symbol)
                    .font(Typo.callout)
                    .foregroundStyle(Theme.ink2)
                    .frame(width: 20)
                    .accessibilityHidden(true)
                ViewThatFits(in: .horizontal) {
                    ForEach(titles, id: \.self) { Text($0).lineLimit(1) }
                }
                .font(Typo.callout)
                .foregroundStyle(Theme.ink)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Space.l)
            .frame(maxWidth: .infinity, minHeight: 40)
            .background(hoverState.wrappedValue ? Theme.fill2 : Theme.fill, in: shape)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(titles.first ?? "")
        .onHover { hovering in withAnimation(Theme.quick) { hoverState.wrappedValue = hovering } }
    }
}
