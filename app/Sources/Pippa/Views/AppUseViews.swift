import PiRPC
import PippaCore
import SwiftUI

// Everything the person sees of `app_use`: the frame and the line over the other app (AppUsePresenter), the third button
// on the question card, the switch in Settings, and the words for steps and receipts.

/// Around the element Pippa uses. A dark and a light edge beside the accent, so it stands out on any window.
struct AppUseFrame: View {
    /// Space around the element for the lines.
    static let margin: CGFloat = 7

    var body: some View {
        RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
            .strokeBorder(Theme.accentFill, lineWidth: 2.5)
            .padding(1.5)
            .background {
                RoundedRectangle(cornerRadius: Radius.control + 1, style: .continuous).strokeBorder(Color.white.opacity(0.85), lineWidth: 5)
            }
            .shadow(color: .black.opacity(0.25), radius: 1.5)
            .padding(1)
            .accessibilityHidden(true)
    }
}

/// One line with what Pippa does, and Stop. While the person uses the app: that she waits, and Continue.
struct AppUsePill: View {
    @ObservedObject var presenter: AppUsePresenter

    var body: some View {
        if let moment = presenter.moment {
            AppUseLineView(moment: moment, paused: presenter.paused, onContinue: presenter.proceed, onStop: presenter.stop)
        }
    }
}

struct AppUseLineView: View {
    var moment: AppUseMoment
    var paused: Bool
    var onContinue: () -> Void = {}
    var onStop: () -> Void = {}

    var body: some View {
        HStack(spacing: Space.ml) {
            Image(systemName: paused ? "pause.fill" : moment.phase == .asking ? "hand.raised.fill" : "cursorarrow.motionlines")
                .font(Typo.caption.weight(.semibold))
                .foregroundStyle(paused || moment.phase == .asking ? Theme.need : Theme.accent)
                .frame(width: 16)
                .accessibilityHidden(true)
            Text(AppUseWords.sentence(moment, paused: paused))
                .font(Typo.callout.weight(.medium)).foregroundStyle(Theme.ink)
                .lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: 340, alignment: .leading)
                .fixedSize()
            if paused { ActionPill(title: T("Continue", table: "Computer"), primary: true, action: onContinue) }
            ActionPill(title: T("Stop", table: "Computer"), action: onStop)
                .help(T("Esc stops Pippa too", table: "Computer"))
        }
        .padding(.leading, Space.l).padding(.trailing, Space.m).padding(.vertical, Space.m)
        .background(Theme.chatCard, in: Capsule(style: .circular))
        .overlay { Capsule(style: .circular).strokeBorder(Theme.hairlineLifted, lineWidth: 1) }
        .shadow(color: .black.opacity(0.18), radius: 8, y: 2)
        .padding(Space.l)
        .accessibilityElement(children: .contain)
    }
}

// MARK: - The question card

extension Confirmations {
    /// The third option of a `confirm`: a yes that lasts for the answer ("Allow in Numbers for this answer").
    static func standingLabel(_ request: PiUIRequest) -> String? {
        request.method == "confirm" && request.options.count == 3 ? request.options[2] : nil
    }
}

/// No and yes, and the longer yes when the card offers one. Only a click says yes; Escape says no.
struct ConfirmAnswers: View {
    var request: PiUIRequest
    var escape: KeyboardShortcut?
    var answer: (PiUIResponse) -> Void

    var body: some View {
        // A card may name its buttons in plain words (no, yes): "Don’t Send", "Send".
        let labels = Confirmations.confirmLabels(request)
        let short = HStack(spacing: Space.m) {
            ActionPill(title: labels.no, shortcut: escape) { answer(.confirmed(false)) }
            ActionPill(title: labels.yes, primary: true) { answer(.confirmed(true)) }
        }
        if let standing = Confirmations.standingLabel(request) {
            let long = ActionPill(title: standing) { answer(.value(standing)) }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Space.m) { long; Spacer(minLength: Space.m); short }
                VStack(alignment: .trailing, spacing: Space.m) { short; long }.frame(maxWidth: .infinity, alignment: .trailing)
            }
        } else {
            HStack(spacing: Space.m) { Spacer(minLength: 0); short }
        }
    }
}

// MARK: - Settings

/// Settings → Permissions: the switch, what it means, and Accessibility while it is missing.
struct AppUseSettings: View {
    var access: IntegrationAccess?
    var isRequesting: Bool
    /// Asks macOS, after a click on this page only.
    var onAllow: () -> Void
    @ObservedObject private var settings = SettingsModel.shared
    private let failureState = State<String?>(initialValue: nil)

    var body: some View {
        let on = settings.inferenceSettings.appUse
        SettingsSection(title: T("Other apps", table: "Computer"),
                        footer: failureState.wrappedValue
                            ?? T("Never in password fields, password managers, browsers, Terminal, the Finder or System Settings. Esc stops her. She can’t undo what she does in other apps.", table: "Computer")) {
            SettingsRow(title: T("Let Pippa use other apps", table: "Computer"),
                        detail: T("In apps you ask her to use, she reads the window, fills in fields and presses buttons. She asks before she starts, and you see every step.", table: "Computer")) {
                Toggle(T("Let Pippa use other apps", table: "Computer"), isOn: binding).labelsHidden().toggleStyle(.switch)
            }
            if on, access != .granted {
                SettingsDivider()
                SettingsRow(title: T("Accessibility is missing", table: "Computer"), detail: T("Your Mac has to allow it once in System Settings.", table: "Computer")) {
                    if isRequesting { ProgressView().controlSize(.small) }
                    else { Button(T("Allow…", table: "Settings"), action: onAllow).pippa(.secondary) }
                }
            }
            if on, settings.inferenceSettings.usesOnlineAI {
                SettingsDivider()
                Text(settings.isRestrictedOnline
                     ? T("Works only with the AI on this Mac or an online AI with Mac access.", table: "Computer")
                     : T("%@ answers you, so it receives what Pippa reads in other apps.", table: "Computer", OnlineServiceNames.activeLabel(for: settings.inferenceSettings)))
                    .font(Typo.footnote).foregroundStyle(Theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                    .settingsBlock()
            }
        }
    }

    private var binding: Binding<Bool> {
        Binding(get: { settings.inferenceSettings.appUse }, set: { on in
            do { try settings.saveAppUse(on); failureState.wrappedValue = nil }
            catch { failureState.wrappedValue = error.localizedDescription }
        })
    }
}

// MARK: - Words

enum AppUseWords {
    /// The line beside the frame. Names the element, never the text that is typed.
    static func sentence(_ moment: AppUseMoment, paused: Bool) -> String {
        let app = AppUseText.line(moment.app.name, 40), label = moment.label
        if paused { return T("You’re using %@, so Pippa waits", table: "Computer", app) }
        switch moment.phase {
        case .looking: return T("Pippa looks at %@", table: "Computer", app)
        case .asking: return T("Pippa needs your answer", table: "Computer")
        case .done: return T("Pippa is working in %@", table: "Computer", app)
        case .acting:
            return switch moment.kind {
            case .press: T("Pippa presses “%@”", table: "Computer", label)
            case .set: T("Pippa fills in “%@”", table: "Computer", label)
            case .pick: T("Pippa chooses “%@”", table: "Computer", label)
            case .key: T("Pippa presses the key %@", table: "Computer", label)
            case .scroll: T("Pippa scrolls in %@", table: "Computer", app)
            case nil: T("Pippa is working in %@", table: "Computer", app)
            }
        }
    }

    /// The step in the work row, from the call's arguments. `app`: the app of the running answer.
    static func step(_ arguments: [String: Any], app: String?) -> String {
        let asked = (arguments["app"] as? String).map { AppUseText.line($0, 40) }.flatMap { $0.isEmpty ? nil : $0 }
        if arguments["action"] as? String == "see" {
            return (asked ?? app).map { T("Looking at %@", table: "Computer", $0) } ?? T("Looking at an app", table: "Computer")
        }
        guard let app else { return T("Working in another app", table: "Computer") }
        return switch (arguments["do"] as? String).flatMap(AppStepKind.init) {
        case .press: T("Pressing a button in %@", table: "Computer", app)
        case .set: T("Filling in a field in %@", table: "Computer", app)
        case .pick: T("Choosing something in %@", table: "Computer", app)
        case .scroll: T("Scrolling in %@", table: "Computer", app)
        case .key: T("Pressing a key in %@", table: "Computer", app)
        case nil: T("Working in %@", table: "Computer", app)
        }
    }

    /// The receipt of an answer with steps in other apps: they are counted, never called saved.
    static func receipt(_ summary: RunSummary, others: (RunSummary) -> (primary: String, unclear: String?)) -> (primary: String, unclear: String?)? {
        guard let steps = summary.appSteps, steps > 0 else { return nil }
        var rest = summary
        rest.appSteps = nil; rest.appUnclear = nil
        let other: (primary: String, unclear: String?) = summary.changes > 0 ? others(rest) : ("", nil)
        let words = steps == 1 ? T("1 step in another app", table: "Computer") : T("%lld steps in other apps", table: "Computer", steps)
        let unclear = summary.appUnclear.map { $0 == 1 ? T("1 step needs checking", table: "Computer") : T("%lld steps need checking", table: "Computer", $0) }
        return ([other.primary, words].filter { !$0.isEmpty }.joined(separator: ", "), [other.unclear, unclear].compactMap { $0 }.joined(separator: ", ").nilIfEmpty)
    }

    /// The permission page: why Pippa has Accessibility. The sentence for people who leave the switch off stays as it was.
    static func accessibilityWhy(on: Bool) -> String {
        on ? T("Reads text in the open app when you ask, and works in apps you allow. Never reads or types passwords.", table: "Computer")
            : MacPermission.accessibility.why
    }

    static func permissionsFooter(on: Bool) -> String {
        on ? T("Pippa only uses your apps when you ask. She can’t undo what she does in other apps.", table: "Computer")
            : T("Pippa only uses your apps when you ask. Changes can be undone, and sending always asks first.", table: "Settings")
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
