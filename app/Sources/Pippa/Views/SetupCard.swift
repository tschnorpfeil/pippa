import AppKit
import PippaCore
import SwiftUI

/// First run, one focused card: private AI on this Mac with one primary button, and a quiet link to connect an online
/// AI (ChatGPT or Claude) instead. A Mac that can't run the local AI leads calmly with the online option.
struct SetupCard: View {
    @ObservedObject var setup: SetupModel
    var showsOnlineOption = true
    var showsPDFHint = true
    private let detailsState: State<Bool>
    private let copiedState = State(initialValue: false)

    /// Settings > General > Storage, where the person sees what takes up room and can free some.
    static let storageSettingsURL = URL(string: "x-apple.systempreferences:com.apple.settings.Storage")!

    init(setup: SetupModel, showsOnlineOption: Bool = true, showsPDFHint: Bool = true) {
        self.setup = setup
        self.showsOnlineOption = showsOnlineOption
        self.showsPDFHint = showsPDFHint
        detailsState = State(initialValue: setup.detailsOpenForSnapshot)
    }

    private func isPayloadMissing(_ problem: PiSetupProblem) -> Bool {
        if case .payloadMissing? = problem.failure { return true }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            HStack(spacing: Space.ml) {
                Image(systemName: symbol).font(Typo.body.weight(.semibold)).foregroundStyle(tint)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 30, height: 30)
                    .background(tintFill, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                    .accessibilityHidden(true)
                Text(headline).font(Typo.headline).foregroundStyle(Theme.ink)
                if case .askDownload = setup.state {
                    RecommendedBadge()
                }
                Spacer()
                if case .downloading(let progress, _) = setup.state, !setup.isWaitingForNetwork {
                    let locale = Locale(identifier: Bundle.module.preferredLocalizations.first ?? "en")
                    Text(progress, format: .percent.precision(.fractionLength(0)).locale(locale))
                        .font(Typo.figure).foregroundStyle(Theme.ink2)
                        .contentTransition(.numericText())
                        .animation(Theme.quick, value: progress)
                }
            }
            switch setup.state {
            case .preparing(let source):
                HStack(spacing: Space.m) {
                    ProgressView().controlSize(.small)
                    Text(source.map { T("Taking over the AI from %@…", table: "App", $0) } ?? T("Getting ready…", table: "App"))
                }
            case .askDownload(let bytes):
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text(T("Everything stays on your Mac. No account needed.", table: "App"))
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
                ActionPill(title: T("Set Up on This Mac", table: "App"), primary: true) { setup.load() }
                if showsOnlineOption {
                    SettingsDivider()
                    Button(T("Use ChatGPT or Claude instead…", table: "App")) { openOnline() }
                        .pippa(.quiet)
                        .font(Typo.footnote)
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
                    Text(T("You can keep using your Mac — progress stays visible at the top of your screen.", table: "App"))
                        .font(Typo.footnote).foregroundStyle(Theme.ink3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if showsOnlineOption {
                    SettingsDivider()
                    Button(T("Use ChatGPT or Claude while waiting…", table: "App")) { openOnline() }
                        .pippa(.quiet)
                        .font(Typo.footnote)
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
                }
                if showsPDFHint { pdfHint }
            case .failed(let problem) where problem.isOutOfSpace:
                Text(problem.message)
                    .foregroundStyle(Theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                FlowRow(spacing: Space.m, maxItemWidth: 260) {
                    ActionPill(title: T("Open Storage Settings…", table: "App"), primary: true) {
                        NSWorkspace.shared.open(Self.storageSettingsURL)
                    }
                    ActionPill(title: T("Check Again", table: "App")) { setup.begin() }
                }
                if showsOnlineOption {
                    SettingsDivider()
                    Button(T("Use ChatGPT or Claude instead…", table: "App")) { openOnline() }
                        .pippa(.quiet)
                        .font(Typo.footnote)
                }
            case .failed(let problem):
                Text(problem.message)
                    .foregroundStyle(Theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                if problem.canRetry {
                    ActionPill(title: T("Try Again", table: "App"), primary: true) { setup.retry() }
                }
                if showsOnlineOption {
                    SettingsDivider()
                    Button(T("Use ChatGPT or Claude instead…", table: "App")) { openOnline() }
                        .pippa(.quiet)
                        .font(Typo.footnote)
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

    private func openOnline() { setup.showsOnlineSetup = true }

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
            let fade = Theme.reduceMotion ? Animation.easeInOut(duration: 0.2) : Theme.quick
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
        switch setup.state {
        case .preparing: 0
        case .askDownload: 1
        case .downloading: setup.isWaitingForNetwork ? 5 : 2
        case .failed: 3
        case .ready: 4
        }
    }

    private var headline: String {
        switch setup.state {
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
        switch setup.state {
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
        switch setup.state {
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
        switch setup.state {
        case .askDownload:
            return "lock.shield"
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
