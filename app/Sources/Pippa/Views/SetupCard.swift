import AppKit
import PippaCore
import SwiftUI

/// First run, one focused card: private AI on this Mac with one primary button, and a quiet link to connect an online
/// AI (ChatGPT or Claude) instead. A Mac that can't run the local AI leads calmly with the online option.
/// After an update that brought a stronger AI, the same card offers it while the earlier one keeps answering.
struct SetupCard: View {
    @ObservedObject var setup: SetupModel
    var showsOnlineOption = true
    var showsPDFHint = true
    /// "Not Now" for the stronger AI; without it the card stays (Settings).
    var postpone: (() -> Void)?
    private let detailsState: State<Bool>
    private let copiedState = State(initialValue: false)

    /// Settings > General > Storage, where the person sees what takes up room and can free some.
    static let storageSettingsURL = URL(string: "x-apple.systempreferences:com.apple.settings.Storage")!

    init(setup: SetupModel, showsOnlineOption: Bool = true, showsPDFHint: Bool = true, postpone: (() -> Void)? = nil) {
        self.setup = setup
        self.showsOnlineOption = showsOnlineOption
        self.showsPDFHint = showsPDFHint
        self.postpone = postpone
        detailsState = State(initialValue: setup.detailsOpenForSnapshot)
    }

    private func isPayloadMissing(_ problem: PiSetupProblem) -> Bool {
        if case .payloadMissing? = problem.failure { return true }
        return false
    }

    /// The card is about a stronger AI while the earlier one answers.
    private var isUpgrade: Bool { setup.upgrade != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            HStack(spacing: Space.ml) {
                Image(systemName: symbol).font(Typo.body.weight(.semibold)).foregroundStyle(tint)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 30, height: 30)
                    .background(tintFill, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                    .accessibilityHidden(true)
                Text(headline).font(Typo.headline).foregroundStyle(Theme.ink)
                if case .askDownload = setup.shown {
                    RecommendedBadge()
                }
                Spacer()
                if case .downloading(let progress, _) = setup.shown, !setup.isWaitingForNetwork {
                    let locale = Locale(identifier: Bundle.module.preferredLocalizations.first ?? "en")
                    Text(progress, format: .percent.precision(.fractionLength(0)).locale(locale))
                        .font(Typo.figure).foregroundStyle(Theme.ink2)
                        .contentTransition(.numericText())
                        .animation(Theme.quick, value: progress)
                }
            }
            switch setup.shown {
            case .preparing(let source):
                HStack(spacing: Space.m) {
                    ProgressView().controlSize(.small)
                    Text(source.map { T("Taking over the AI from %@…", table: "App", $0) } ?? T("Getting ready…", table: "App"))
                }
            case .askDownload(let bytes):
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text(isUpgrade ? T("It runs on your Mac, too. Until it is there, Pippa keeps answering with the one you have.", table: "App")
                         : T("The AI runs on your Mac. No account needed.", table: "App"))
                        .foregroundStyle(Theme.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(T("One-time download of %1$@ (%2$@).", table: "App",
                           ModelDownloadSize.gigabytes(bytes), ModelDownloadSize.durationText(bytes)))
                        .font(Typo.footnote).foregroundStyle(Theme.ink3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if setup.isExpensiveNetwork {
                    HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                        Image(systemName: "antenna.radiowaves.left.and.right")
                            .font(Typo.caption).foregroundStyle(Theme.need)
                            .accessibilityHidden(true)
                        Text(T("You’re on a hotspot or Low Data Mode. Wi-Fi is recommended for this download.", table: "App"))
                            .font(Typo.footnote).foregroundStyle(Theme.need)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                HStack(spacing: Space.m) {
                    ActionPill(title: isUpgrade ? T("Load It", table: "App") : T("Set Up on This Mac", table: "App"), primary: true) { setup.load() }
                    notNow
                }
                if showsOnlineOption {
                    SettingsDivider()
                    alternativeLinks(onlineTitle: T("Use ChatGPT or Claude instead…", table: "App"))
                }
                if showsPDFHint { pdfHint }
            case .downloading(let progress, let remaining):
                if setup.isWaitingForNetwork {
                    HStack(spacing: Space.m) {
                        ProgressView().controlSize(.small)
                        Text(T("Waiting for internet… Pippa will pick up where she left off.", table: "App"))
                            .foregroundStyle(Theme.ink2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: Space.m) {
                        ActionPill(title: T("Pause", table: "Views")) { setup.stopDownload() }
                        Spacer()
                    }
                } else {
                    ProgressBar(value: progress)
                    HStack(spacing: Space.m) {
                        Text(remaining.map { $0 < 60 ? T("Less than a minute left", table: "App") : T("About %@ left", table: "App", Self.duration($0)) } ?? T("Loading…", table: "App"))
                            .font(Typo.footnote).foregroundStyle(Theme.ink3).monospacedDigit()
                            .contentTransition(.numericText())
                            .animation(Theme.quick, value: remaining)
                        Spacer()
                        ActionPill(title: T("Pause", table: "Views")) { setup.stopDownload() }
                    }
                    Text(isUpgrade ? T("Pippa keeps answering meanwhile.", table: "App")
                         : T("You can keep using your Mac — progress stays visible at the top of your screen.", table: "App"))
                        .font(Typo.footnote).foregroundStyle(Theme.ink3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if showsOnlineOption {
                    SettingsDivider()
                    alternativeLinks(onlineTitle: T("Use ChatGPT or Claude while waiting…", table: "App"))
                }
                if showsPDFHint {
                    Label(T("Meanwhile, drop photos or PDFs here to make one PDF.", table: "Views"), systemImage: "doc.richtext")
                        .font(Typo.footnote).foregroundStyle(Theme.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, Space.xs)
                }
            case .failed(let problem) where setup.lead == .online && !isPayloadMissing(problem):
                Text(T("This Mac doesn’t have enough memory for the built-in AI. Connect ChatGPT or Claude below to get started right away.", table: "App"))
                    .foregroundStyle(Theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                if showsOnlineOption {
                    ActionPill(title: T("Connect ChatGPT or Claude", table: "App"), primary: true) { openOnline() }
                    SettingsDivider()
                    localServerLink
                }
                if showsPDFHint { pdfHint }
            case .failed(let problem) where problem.isOutOfSpace:
                Text(problem.message)
                    .foregroundStyle(Theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                stillAnswers
                FlowRow(spacing: Space.m, maxItemWidth: 260) {
                    ActionPill(title: T("Check Again", table: "App")) { setup.begin() }
                    ActionPill(title: T("Open Storage Settings…", table: "App"), primary: true) {
                        NSWorkspace.shared.open(Self.storageSettingsURL)
                    }
                    notNow
                }
                if showsOnlineOption {
                    SettingsDivider()
                    alternativeLinks(onlineTitle: T("Use ChatGPT or Claude instead…", table: "App"))
                }
            case .failed(let problem):
                Text(problem.message)
                    .foregroundStyle(Theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                stillAnswers
                HStack(spacing: Space.m) {
                    if problem.canRetry {
                        ActionPill(title: T("Try Again", table: "App"), primary: true) { setup.retry() }
                    }
                    notNow
                }
                if showsOnlineOption {
                    SettingsDivider()
                    alternativeLinks(onlineTitle: T("Use ChatGPT or Claude instead…", table: "App"))
                }
                if problem.canRetry && !problem.isOutOfSpace {
                    details(problem)
                }
            case .ready:
                Label(T("Ready", table: "App"), systemImage: "checkmark.circle").foregroundStyle(Theme.ok)
            }
        }
        .font(Typo.callout)
        .padding(Space.xl + 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .raised(Radius.panel)
        .animation(Theme.arrive, value: stage)
    }

    /// What went wrong concerns the stronger AI only.
    @ViewBuilder private var stillAnswers: some View {
        if isUpgrade { Text(T("Pippa keeps answering meanwhile.", table: "App")).font(Typo.footnote).foregroundStyle(Theme.ink3) }
    }

    @ViewBuilder private var notNow: some View {
        if isUpgrade, let postpone { ActionPill(title: T("Not Now", table: "App"), action: postpone) }
    }

    private func openOnline() { setup.showsOnlineSetup = true }
    private func openLocalServer() { setup.showsLocalServerSetup = true }

    private func alternativeLinks(onlineTitle: String) -> some View {
        FlowRow(spacing: Space.l, maxItemWidth: 360) {
            Button(onlineTitle) { openOnline() }
                .pippa(.quiet)
                .font(Typo.footnote)
            localServerLink
        }
    }

    private var localServerLink: some View {
        Button(T("Use LM Studio or Ollama…", table: "App")) { openLocalServer() }
            .pippa(.quiet)
            .font(Typo.footnote)
    }

    /// What works before any AI is set up.
    private var pdfHint: some View {
        Label(T("Works right away, without any AI: drop photos or PDFs here to make one PDF.", table: "Views"), systemImage: "doc.richtext")
            .font(Typo.footnote).foregroundStyle(Theme.ink2)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func details(_ problem: PiSetupProblem) -> some View {
        if !problem.details.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            DisclosureGroup(isExpanded: detailsState.projectedValue) {
                VStack(alignment: .leading, spacing: Space.s) {
                    Text(problem.details)
                        .font(Typo.caption.monospaced()).foregroundStyle(Theme.ink2)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    copyButton(problem.details)
                }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Space.m)
                    .background(Theme.chatInset, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                    .padding(.top, Space.xs)
            } label: {
                Text(T("Details", table: "App")).font(Typo.caption).foregroundStyle(Theme.ink3)
            }
        }
    }

    /// Copies the details for a request for help; shows "Copied" with a check mark for a moment (a fade, with Reduce Motion).
    private func copyButton(_ text: String) -> some View {
        let copied = copiedState.wrappedValue
        return Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            let fade = Theme.press ?? Theme.Curve.fade
            withAnimation(fade) { copiedState.wrappedValue = true }
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                withAnimation(fade) { copiedState.wrappedValue = false }
            }
        } label: {
            Label(copied ? T("Copied", table: "App") : T("Copy", table: "App"), systemImage: copied ? "checkmark" : "doc.on.doc")
                .font(Typo.footnote).foregroundStyle(Theme.ink3)
                .contentTransition(Theme.reduceMotion ? .opacity : .symbolEffect(.replace))
                .frame(minHeight: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(T("Copy Details", table: "App"))
    }

    /// Which of the card's states shows, for animating between them (not the progress inside one).
    private var stage: Int {
        switch setup.shown {
        case .preparing: 0
        case .askDownload: 1
        case .downloading: setup.isWaitingForNetwork ? 5 : 2
        case .failed: 3
        case .ready: 4
        }
    }

    private var headline: String {
        if isUpgrade {
            if case .downloading(let progress, _) = setup.shown, setup.isWaitingForNetwork || progress < 0.99 {
                return T("Downloading the stronger AI", table: "App")
            }
            if case .downloading = setup.shown { return T("Finishing setup…", table: "App") }
            return T("A stronger AI for your Mac", table: "App")
        }
        switch setup.shown {
        case .askDownload:
            return T("Private on this Mac", table: "App")
        case .downloading(let progress, let remaining):
            if setup.isWaitingForNetwork { return T("Downloading Pippa’s private AI", table: "App") }
            if progress >= 0.99 { return T("Finishing setup…", table: "App") }
            if progress < 0.05 && remaining == nil { return T("Preparing Pippa’s AI…", table: "App") }
            return T("Downloading Pippa’s private AI", table: "App")
        case .failed(let problem) where setup.lead == .online && !isPayloadMissing(problem):
            return T("Use Pippa with an Online AI", table: "App")
        default:
            return T("Pippa’s AI", table: "App")
        }
    }

    private var tint: Color {
        switch setup.shown {
        case .askDownload:
            return Theme.accent
        case .failed(let problem) where setup.lead == .online && !isPayloadMissing(problem):
            return Theme.accent
        case .failed(let problem) where problem.isOutOfSpace:
            return Theme.ink2
        case .failed:
            return Theme.need
        case .ready:
            return Theme.ok
        default:
            return Theme.ink2
        }
    }

    private var tintFill: Color {
        switch setup.shown {
        case .askDownload:
            return Theme.accentTint
        case .failed(let problem) where setup.lead == .online && !isPayloadMissing(problem):
            return Theme.accentTint
        case .failed(let problem) where problem.isOutOfSpace:
            return Theme.fill
        case .failed:
            return Theme.needTint
        case .ready:
            return Theme.okTint
        default:
            return Theme.fill
        }
    }

    private var symbol: String {
        switch setup.shown {
        case .askDownload:
            return isUpgrade ? "arrow.up.circle" : "lock.shield"
        case .downloading:
            return setup.isWaitingForNetwork ? "wifi.slash" : "arrow.down.circle"
        case .failed(let problem) where setup.lead == .online && !isPayloadMissing(problem):
            return "cloud"
        case .failed(let problem) where problem.isOutOfSpace:
            return "internaldrive"
        case .failed:
            return "exclamationmark.triangle"
        case .ready:
            return "checkmark"
        default:
            return "arrow.down.circle"
        }
    }

    /// "45 sec", "6 min", "1 hr, 20 min". (Under a minute it says the seconds, never "1 min".)
    static func duration(_ seconds: TimeInterval) -> String {
        let formatter = DateComponentsFormatter()
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: Bundle.module.preferredLocalizations.first ?? "en")
        formatter.calendar = calendar
        formatter.unitsStyle = .short
        formatter.allowedUnits = seconds < 60 ? [.second] : seconds >= 3600 ? [.hour, .minute] : [.minute]
        return formatter.string(from: seconds) ?? ""
    }
}

/// A thin determinate bar in the accent colour: drawn by hand so it looks the same in every window state (the system
/// bar turns grey and nearly invisible in a window that is not key).
private struct ProgressBar: View {
    var value: Double

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.fill2)
                Capsule().fill(Theme.accent)
                    .frame(width: max(6, geometry.size.width * min(1, max(0, value))))
                    .animation(Theme.arrive, value: value)
            }
        }
        .frame(height: 6)
        .accessibilityElement()
        .accessibilityValue(Text(value, format: .percent.precision(.fractionLength(0))))
    }
}
