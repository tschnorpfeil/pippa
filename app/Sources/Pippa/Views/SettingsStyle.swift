import SwiftUI

// The settings window's look: the chat's background, groups like the chat's cards, one small set of type sizes.
// Roles: page title 20 rounded, section title 13 semibold, row title 13 (`Typo.callout`), explanation and status 12 in
// `Theme.ink2` (`Typo.footnote`). A row says one line; what it leaves out stands behind its info button. Switches, pop-up
// buttons and text fields stay macOS controls.

/// One page: its title with one sentence below it, then the sections, on the chat's background. The text column keeps a
/// readable width while the window grows.
struct SettingsScroll<Content: View>: View {
    var tab: SettingsTab
    @ViewBuilder var content: Content
    private let isNarrowState = State(initialValue: false)

    var body: some View {
        let narrowThreshold = SettingsWindow.width - 1
        ScrollView {
            VStack(alignment: .leading, spacing: Space.xxl) {
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text(tab.title)
                        .font(.system(size: 20, weight: .semibold, design: .rounded))
                        .foregroundStyle(Theme.ink)
                        .accessibilityAddTraits(.isHeader)
                    Text(tab.subtitle)
                        .font(Typo.callout)
                        .foregroundStyle(Theme.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                content
            }
            .frame(maxWidth: SettingsWindow.measure, alignment: .leading)
            .padding(.horizontal, SettingsWindow.margin)
            .padding(.top, Space.xl)
            .padding(.bottom, SettingsWindow.margin)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .onGeometryChange(for: Bool.self) { $0.size.width < narrowThreshold } action: { isNarrowState.wrappedValue = $0 }
        .environment(\.settingsAreNarrow, isNarrowState.wrappedValue)
        .font(Typo.callout)
        .foregroundStyle(Theme.ink)
        .background(Color(nsColor: Theme.chatTint))
    }
}

private struct SettingsAreNarrowKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// The window is smaller than a new one: rows with columns stack them.
    var settingsAreNarrow: Bool {
        get { self[SettingsAreNarrowKey.self] }
        set { self[SettingsAreNarrowKey.self] = newValue }
    }
}

/// A group of rows with its title above it and, if given, a sentence below it. The group is the only surface: rows are
/// separated by `SettingsDivider`, never boxed again.
struct SettingsSection<Content: View>: View {
    var title: String?
    var footer: String?
    /// What the footer leaves out, behind an info button beside the title.
    var info: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            if let title {
                HStack(spacing: Space.xxs) {
                    Text(title).font(Typo.callout.weight(.semibold)).foregroundStyle(Theme.ink)
                        .accessibilityAddTraits(.isHeader)
                    if let info { InfoButton(title: title, text: info) }
                }
            }
            VStack(alignment: .leading, spacing: 0) { content }
                .padding(.horizontal, Space.xl).padding(.vertical, Space.xxs)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.chatCard, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: Radius.card, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1) }
            if let footer { SettingsNote(footer) }
        }
    }
}

/// The line between two rows of a group.
struct SettingsDivider: View {
    var body: some View { Rectangle().fill(Theme.hairline).frame(height: 1) }
}

/// An explanation: 12 pt, `ink2`.
struct SettingsNote: View {
    var text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(Typo.footnote).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
    }
}

/// A status: a sign (green check for "Connected", "Ready") and the words, 12 pt. The colour is never the only signal.
struct SettingsStatus: View {
    var symbol: String
    var color: Color
    var text: String
    var body: some View {
        HStack(spacing: Space.xs) {
            Image(systemName: symbol).foregroundStyle(color).accessibilityHidden(true)
            Text(text).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
        }
        .font(Typo.footnote)
        .accessibilityElement(children: .combine)
    }
}

/// Calm pill marking the recommended choice.
struct RecommendedBadge: View {
    var body: some View {
        Text(T("Recommended", table: "Settings"))
            .font(Typo.caption.weight(.medium))
            .foregroundStyle(Theme.accent)
            .padding(.horizontal, Space.m)
            .padding(.vertical, Space.xxs)
            .background(Theme.accentTint, in: Capsule())
            .fixedSize()
    }
}

/// Calm green pill marking the AI that answers now.
struct ActiveBadge: View {
    var body: some View {
        HStack(spacing: Space.xs) {
            Image(systemName: "checkmark.circle.fill")
                .font(Typo.caption)
                .accessibilityHidden(true)
            Text(T("Active", table: "Settings"))
                .font(Typo.caption.weight(.medium))
        }
        .foregroundStyle(Theme.ok)
        .padding(.horizontal, Space.m)
        .padding(.vertical, Space.xxs)
        .background(Theme.okTint, in: Capsule())
        .fixedSize()
    }
}

/// The one summary at the top of a page: a sign, a line in semibold and one sentence.
struct SettingsBanner<Content: View>: View {
    var symbol: String
    var color: Color
    var ground: Color
    var edge: Color
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: Space.l) {
            Image(systemName: symbol)
                .font(Typo.body.weight(.semibold))
                .foregroundStyle(color)
                .frame(width: 30, height: 30)
                .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Space.xxs) { content }
                .layoutPriority(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Space.xl)
        .padding(.vertical, Space.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ground, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: Radius.card, style: .continuous).strokeBorder(edge, lineWidth: 1) }
    }
}

/// Calm top banner in Settings → AI showing at a glance whether everything stays on this Mac
/// or which online AI is active. The switch is in the row for this Mac.
struct PrivacyModeBanner: View {
    enum Mode: Equatable {
        /// `web`: web search is on for the AI on this Mac. `serverName`: the person's own model server on this Mac.
        case localOnly(web: Bool, serverName: String? = nil)
        case online(serviceName: String)
        case onlineWithMacAccess(serviceName: String)
    }

    var mode: Mode

    var body: some View {
        SettingsBanner(symbol: symbol, color: foreground, ground: bannerTint, edge: borderColor) {
            Text(title)
                .font(Typo.callout.weight(.semibold))
                .foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            SettingsNote(subtitle)
        }
    }

    private var symbol: String {
        switch mode {
        case .localOnly: "lock.shield.fill"
        case .online: "cloud.fill"
        case .onlineWithMacAccess: "exclamationmark.shield.fill"
        }
    }

    private var foreground: Color {
        switch mode {
        case .localOnly: Theme.ok
        case .online: Theme.accent
        case .onlineWithMacAccess: Theme.need
        }
    }

    private var bannerTint: Color {
        switch mode {
        case .localOnly: Theme.okTint
        case .online: Theme.accentTint
        case .onlineWithMacAccess: Theme.needTint
        }
    }

    private var borderColor: Color {
        switch mode {
        case .localOnly: Theme.ok.opacity(0.22)
        case .online: Theme.accent.opacity(0.22)
        case .onlineWithMacAccess: Theme.need.opacity(0.28)
        }
    }

    private var title: String {
        switch mode {
        case .localOnly:
            T("Private on this Mac", table: "Settings")
        case .online(let serviceName):
            T("Using %@", table: "Settings", serviceName)
        case .onlineWithMacAccess(let serviceName):
            T("Using %@ with Mac access", table: "Settings", serviceName)
        }
    }

    private var subtitle: String {
        switch mode {
        case .localOnly(let web, let serverName):
            (serverName.map { T("Connected to %@ on this Mac. Pippa only connects to addresses on this Mac.", table: "Settings", $0) }
             ?? T("The AI runs on this Mac. Your questions, files, and notes go to no online AI unless you send them there yourself.", table: "Settings"))
                + (web ? " " + T("Web searches and page visits go online.", table: "Settings") : "")
        case .online(let serviceName):
            T("Your questions go to %@. To share something from your Mac, review it first with +.", table: "Settings", serviceName)
        case .onlineWithMacAccess(let serviceName):
            T("%@ can read your Mac apps and files when you ask. Confirmations still apply.", table: "Settings", serviceName)
        }
    }
}

/// Visual 3-step summary shown before online sign-in: where typed text goes, what stays gated, and how to switch back.
struct OnlineDataFlowStrip: View {
    var providerName: String?

    private var destination: String {
        providerName ?? T("Online AI", table: "Settings")
    }

    private var directPoint: String {
        if let providerName {
            return T("Goes straight from your Mac to %@", table: "Settings", providerName)
        }
        return T("Goes straight from your Mac to the online AI you choose", table: "Settings")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            HStack(spacing: Space.s) {
                flowNode(symbol: "laptopcomputer", label: T("This Mac", table: "Settings"))
                flowConnector
                Image(systemName: "lock.fill")
                    .font(Typo.caption)
                    .foregroundStyle(Theme.ink3)
                flowConnector
                flowNode(symbol: "cloud", label: destination)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(T("Data flow: This Mac directly to %@", table: "Settings", destination))

            VStack(alignment: .leading, spacing: Space.xs) {
                point(symbol: "arrow.right", text: directPoint)
                point(symbol: "eye", text: T("Mail, files, Calendar, Reminders, Notes, Contacts & Photos only after you review", table: "Settings"))
                point(symbol: "arrow.uturn.backward", text: T("Switch back to this Mac anytime", table: "Settings"))
            }
        }
        .padding(.horizontal, Space.l)
        .padding(.vertical, Space.ml)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.chatInset, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                .strokeBorder(Theme.hairline, lineWidth: 1)
        }
    }

    private func flowNode(symbol: String, label: String) -> some View {
        HStack(spacing: Space.xs) {
            Image(systemName: symbol).font(Typo.footnote).foregroundStyle(Theme.ink2)
            Text(label).font(Typo.footnote.weight(.medium)).foregroundStyle(Theme.ink).lineLimit(1)
        }
    }

    private var flowConnector: some View {
        Rectangle().fill(Theme.hairline).frame(height: 1).frame(maxWidth: 28)
    }

    private func point(symbol: String, text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
            Image(systemName: symbol)
                .font(Typo.caption)
                .foregroundStyle(Theme.ink3)
                .frame(width: 14, alignment: .center)
                .accessibilityHidden(true)
            Text(text)
                .font(Typo.footnote)
                .foregroundStyle(Theme.ink2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The symbol of a thing in a list (an app, a source of answers, an entry): a quiet tile, never read out.
struct SettingsIcon: View {
    var symbol: String
    var body: some View {
        Image(systemName: symbol)
            .font(Typo.callout.weight(.medium))
            .foregroundStyle(Theme.ink2)
            .frame(width: 28, height: 28)
            .background(Theme.fill, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// What a row is about: a symbol for things in a list, the title with its info button, one line of explanation.
struct SettingsLabel: View {
    var symbol: String?
    var title: String
    var detail: String?
    var info: String?

    var body: some View {
        HStack(spacing: Space.l) {
            if let symbol { SettingsIcon(symbol: symbol) }
            VStack(alignment: .leading, spacing: Space.xxs) {
                HStack(spacing: Space.xxs) {
                    Text(title).font(Typo.callout).foregroundStyle(Theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    if let info { InfoButton(title: title, text: info) }
                }
                if let detail {
                    Text(detail).font(Typo.footnote).foregroundStyle(Theme.ink2).monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// One row in a group: title, explanation, control.
struct SettingsRow<Trailing: View>: View {
    var symbol: String?
    var title: String
    var detail: String?
    var selectable = false
    /// More about it behind an info button: the row itself says one sentence.
    var info: String?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: Space.l) {
            SettingsLabel(symbol: symbol, title: title, detail: detail, info: info)
                .modifier(Selectable(on: selectable))
                .layoutPriority(1)
            Spacer(minLength: Space.m)
            // The control keeps its whole label and the text on the left wraps instead: German labels run longer.
            trailing.fixedSize()
        }
        .settingsBlock()
    }
}

/// A row that opens to show more. The whole row can be clicked, not only its chevron.
struct SettingsDisclosure<Content: View>: View {
    var symbol: String?
    var title: String
    var detail: String?
    @Binding var isExpanded: Bool
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(isExpanded ? Theme.leave : Theme.arrive) { isExpanded.toggle() }
            } label: {
                HStack(spacing: Space.l) {
                    SettingsLabel(symbol: symbol, title: title, detail: detail)
                        .layoutPriority(1)
                    Spacer(minLength: Space.m)
                    Image(systemName: "chevron.right")
                        .font(Typo.caption.weight(.semibold))
                        .foregroundStyle(Theme.ink3)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .accessibilityHidden(true)
                }
                .settingsBlock()
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityValue(isExpanded ? T("Expanded", table: "Settings") : T("Collapsed", table: "Settings"))
            if isExpanded { content }
        }
    }
}

/// What didn't work, in the group it is about.
struct SettingsProblem: View {
    var text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(Typo.footnote).foregroundStyle(Theme.need).fixedSize(horizontal: false, vertical: true)
    }
}

/// "i": what a row leaves out, in a popover.
struct InfoButton: View {
    var title: String
    var text: String
    private let openState = State(initialValue: false)

    var body: some View {
        Button { openState.wrappedValue.toggle() } label: {
            Image(systemName: "info.circle").font(Typo.footnote).foregroundStyle(Theme.ink3)
                .frame(width: 20, height: 16).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(T("More about this", table: "Settings"))
        .accessibilityLabel(T("More about this", table: "Settings") + ": " + title)
        .popover(isPresented: openState.projectedValue, arrowEdge: .bottom) {
            Text(text).font(Typo.footnote).foregroundStyle(Theme.ink).lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 280, alignment: .leading).padding(Space.xl)
        }
    }
}

private struct Selectable: ViewModifier {
    var on: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if on { content.textSelection(.enabled) } else { content }
    }
}

extension View {
    /// The vertical rhythm of a group's rows (the group adds the rest of its 16 pt inner padding).
    func settingsBlock() -> some View {
        padding(.vertical, Space.ml).frame(maxWidth: .infinity, alignment: .leading)
    }
}

enum ButtonKind {
    /// The page's one main action: accent fill, white text. At most one per page.
    case primary
    /// The grey capsule every other button is, Cancel included, like the chat's `ActionPill`.
    case secondary
    /// A link: accent text, no border; red when it deletes.
    case quiet
}

extension View {
    @ViewBuilder func pippa(_ kind: ButtonKind) -> some View {
        switch kind {
        case .primary: buttonStyle(MainButtonStyle())
        case .secondary: buttonStyle(SecondaryButtonStyle())
        case .quiet: buttonStyle(LinkButtonStyle())
        }
    }
}

/// A capsule filled with `Theme.accentFill` (not the lighter `accent`, which white text doesn't read on).
private struct MainButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Typo.callout.weight(.medium))
            .foregroundStyle(enabled ? Color.white : Theme.ink3)
            .padding(.horizontal, Space.xl).frame(height: 28)
            .background(enabled ? Theme.accentFill : Theme.fill3, in: Capsule())
            .brightness(enabled && configuration.isPressed ? -0.08 : 0)
            .contentShape(Capsule())
    }
}

/// The one look of everything that is not the main action: a grey capsule.
private struct SecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Typo.callout.weight(.medium))
            .foregroundStyle(!enabled ? Theme.ink3 : configuration.role == .destructive ? Theme.bad : Theme.ink)
            .padding(.horizontal, Space.xl).frame(height: 28)
            .background(enabled && configuration.isPressed ? Theme.fill3 : Theme.fill2, in: Capsule())
            .contentShape(Capsule())
    }
}

/// The one link look: accent text.
private struct LinkButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(!enabled ? Theme.ink3 : configuration.role == .destructive ? Theme.bad : Theme.accent)
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(Rectangle())
    }
}
