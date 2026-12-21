import AppKit
import PippaCore
import SwiftUI
import UniformTypeIdentifiers

/// The composer and shortcuts when ready, setup and local PDF tools before the first download.
struct Welcome: View {
    @ObservedObject var chat: ChatModel
    @ObservedObject var setup: SetupModel
    @ObservedObject private var proactivity = ProactivityCoordinator.shared
    @ObservedObject private var settingsModel = SettingsModel.shared
    private let focusTriggerState = State(initialValue: 0)

    /// First run with no AI ready yet: hide the dead composer and keep the One PDF file-drop path prominent instead.
    private var hidesComposer: Bool { setup.needsAttention && !setup.canAnswer }

    /// What Pippa prepared, shown under the composer only while calm notices are on and something waits.
    private var showsReady: Bool {
        proactivity.settings.enabled && !proactivity.openMatters.isEmpty && !setup.needsAttention
    }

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
                        mainContent
                    }
                }
                .animation(Theme.arrive, value: setup.isCheckingInitialState)
                .padding(.vertical, Space.x4)
                .frame(maxWidth: .infinity)
                // Center the complete introduction when there is room; shorter windows scroll naturally.
                .frame(minHeight: geometry.size.height, alignment: .center)
            }
            .scrollIndicators(.never)
        }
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

    private var mainContent: some View {
        VStack(spacing: Space.x3) {
            greeting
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
            }
            if showsReady {
                ReadyStrip(matters: Array(proactivity.openMatters.prefix(2)), coordinator: proactivity)
                    .frame(maxWidth: Layout.cardMax)
                    .padding(.horizontal, Layout.gutter)
                    .transition(.opacity)
            }
            if setup.canAnswer && !setup.needsAttention {
                // Keep the field in place while typing. A shortcut must never replace a draft or send its files.
                let idle = chat.composer.isEmpty && !chat.isAnswering && chat.review == nil
                taskCardsGrid
                    .opacity(idle ? 1 : 0)
                    .allowsHitTesting(idle)
                    .accessibilityHidden(!idle)
                    .disabled(!idle)
                    .animation(Theme.quick, value: idle)
            }
        }
        .animation(Theme.arrive, value: setup.needsAttention)
        .animation(Theme.arrive, value: hidesComposer)
        .animation(Theme.arrive, value: chat.attachments.isEmpty)
        .animation(Theme.arrive, value: showsReady)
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

    private var greetingSubtitle: String {
        if !setup.canAnswer {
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
        chat.draft = prompt
        chat.send()
    }

    private var taskCardsGrid: some View {
        let limited = settingsModel.isRestrictedOnline
        let rules = settingsModel.inferenceSettings.sharing
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: Space.ml)], spacing: Space.ml) {
            if limited {
                TaskCardButton(symbol: "envelope.badge", tint: .mail, title: T("Write a polite reply", table: "App"),
                               subtitle: T("Start with your own words", table: "App")) {
                    chat.draft = T("Help me write a polite reply to:", table: "App") + " "
                    focusTriggerState.wrappedValue &+= 1
                }
                if rules.mail == .ask {
                    TaskCardButton(symbol: "envelope", tint: .mail, title: T("Check an email", table: "App"),
                                   subtitle: T("Choose a message in Mail first", table: "App")) { chat.share(.mail) }
                }
            } else {
                TaskCardButton(symbol: "calendar", tint: .calendar, title: T("My week ahead", table: "App"),
                               subtitle: T("Appointments & due reminders", table: "App")) {
                    askNow(T("What’s on my calendar and reminders this week?", table: "App"))
                }
                TaskCardButton(symbol: "envelope", tint: .mail, title: T("Check my emails", table: "App"),
                               subtitle: T("See what still needs a reply", table: "App")) {
                    askNow(T("Which emails still need a reply from me?", table: "App"))
                }
            }
            if !limited || rules.documents == .ask || rules.photos == .ask {
                TaskCardButton(symbol: "doc.text.magnifyingglass", tint: .document, title: T("Explain a letter or bill", table: "App"),
                               subtitle: limited ? T("Review before sharing", table: "App") : T("Pick a PDF or photo for deadlines", table: "App")) {
                    var types: [UTType] = []
                    if !limited || rules.documents == .ask { types.append(.pdf) }
                    if !limited || rules.photos == .ask { types.append(.image) }
                    addFiles(types: types, prefill: T("Explain this document in plain words, what I need to do, and any deadlines.", table: "App"))
                }
            }
            TaskCardButton(symbol: "doc.richtext", tint: .pdf, title: T("Photos into 1 PDF", table: "App"),
                           subtitle: T("Works privately on this Mac", table: "App")) { addFiles(types: [.image, .pdf]) }
        }
        .frame(maxWidth: Layout.cardMax)
        .padding(.horizontal, Layout.gutter)
    }
}

/// "Ready for you" under the composer: the newest prepared items with Open and Done, and the way to the rest.
private struct ReadyStrip: View {
    var matters: [ProactiveMatter]
    var coordinator: ProactivityCoordinator

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Space.m) {
                Text(T("Ready for you", table: "Views")).font(Typo.callout.weight(.semibold)).foregroundStyle(Theme.ink)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: Space.m)
                Button(T("See all in For You", table: "Views")) { coordinator.openDesk() }
                    .pippa(.quiet).font(Typo.footnote.weight(.medium))
            }
            .padding(.horizontal, Space.card).padding(.top, Space.l).padding(.bottom, Space.s)
            ForEach(matters) { matter in
                SettingsDivider()
                HStack(spacing: Space.ml) {
                    Image(systemName: RoutineUI.kindIcon(matter.kind))
                        .font(Typo.callout.weight(.medium)).foregroundStyle(Theme.accent).frame(width: 18)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(matter.title).font(Typo.callout.weight(.medium)).foregroundStyle(Theme.ink).lineLimit(1)
                        if !matter.summary.isEmpty {
                            Text(matter.summary.split(whereSeparator: \.isNewline).first.map(String.init) ?? matter.summary)
                                .font(Typo.footnote).foregroundStyle(Theme.ink2).lineLimit(1)
                        }
                    }
                    .layoutPriority(1)
                    Spacer(minLength: Space.m)
                    ActionPill(title: T("Open", table: "Views"), primary: true) {
                        coordinator.openInChat(matter, autoSend: false, surface: .panel)
                    }
                    ActionPill(title: T("Done", table: "Island")) { coordinator.markDone(matter, surface: .panel) }
                }
                .padding(.horizontal, Space.card).padding(.vertical, Space.ml)
                .accessibilityElement(children: .contain)
            }
        }
        .raised(Radius.card)
    }
}

private struct TaskCardButton: View {
    var symbol: String
    var tint: Theme.DiscoveryTint
    var title: String
    var subtitle: String
    var action: () -> Void
    private let hoverState = State(initialValue: false)

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
        Button(action: action) {
            HStack(alignment: .top, spacing: Space.ml) {
                Image(systemName: symbol)
                    .font(Typo.callout.weight(.semibold))
                    .foregroundStyle(tint.foreground)
                    .frame(width: 28, height: 28)
                    .background(tint.background, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Space.xxs) {
                    Text(title)
                        .font(Typo.callout.weight(.semibold))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(Typo.footnote)
                        .foregroundStyle(Theme.ink2)
                        .multilineTextAlignment(.leading)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(Space.card)
            .frame(maxWidth: .infinity, minHeight: 68, alignment: .topLeading)
            .background {
                if hoverState.wrappedValue {
                    Color.clear.raised(Radius.card, lifted: true)
                } else {
                    shape.fill(Theme.fill)
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovering in withAnimation(Theme.quick) { hoverState.wrappedValue = hovering } }
    }
}
