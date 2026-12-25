import AppKit
import PippaCore
import SwiftUI

// Pippa's colors, type, motion and surfaces. Everything else uses system controls and system fonts.

enum Theme {
    static func dyn(_ light: NSColor, _ dark: NSColor) -> NSColor { Shades(light: light, dark: dark).color }

    /// A colour by appearance. `contrast`: the pair while “Increase contrast” is on, where it differs.
    struct Shades: Sendable {
        var light: NSColor, dark: NSColor
        var contrast: (light: NSColor, dark: NSColor)?

        /// macOS names a high-contrast appearance only while the setting is on, so checks ask here by name.
        func pick(_ match: NSAppearance.Name?) -> NSColor {
            let isDark = match == .darkAqua || match == .accessibilityHighContrastDarkAqua
            if let contrast, match == .accessibilityHighContrastAqua || match == .accessibilityHighContrastDarkAqua { return isDark ? contrast.dark : contrast.light }
            return isDark ? dark : light
        }

        var color: NSColor {
            NSColor(name: nil) { pick($0.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua])) }
        }
    }

    static func dynamic(light: NSColor, dark: NSColor) -> Color { Color(nsColor: dyn(light, dark)) }

    static func hex(_ v: Int, _ alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((v >> 16) & 0xff) / 255, green: CGFloat((v >> 8) & 0xff) / 255, blue: CGFloat(v & 0xff) / 255, alpha: alpha)
    }

    private static let inkL = 0x202735, inkD = 0xEDF1F7
    private static func inkA(_ l: CGFloat, _ d: CGFloat) -> Color { dynamic(light: hex(inkL, l), dark: hex(inkD, d)) }
    private static func inkShades(_ l: CGFloat, _ d: CGFloat, contrast: (CGFloat, CGFloat)) -> Shades {
        Shades(light: hex(inkL, l), dark: hex(inkD, d), contrast: (hex(inkL, contrast.0), hex(inkD, contrast.1)))
    }
    /// An edge that is barely there, and clearly there while “Increase contrast” is on.
    private static func edge(_ light: NSColor, _ dark: NSColor) -> Color {
        Color(nsColor: Shades(light: light, dark: dark, contrast: (hex(inkL, 0.55), hex(inkD, 0.55))).color)
    }
    private static func whiteA(_ l: CGFloat, _ d: CGFloat) -> Color { dynamic(light: hex(inkL, l), dark: NSColor(white: 1, alpha: d)) }

    // Text
    static let ink = inkA(1, 1)
    static let secondary = inkShades(0.78, 0.72, contrast: (0.94, 0.90))
    static let ink2 = Color(nsColor: secondary.color)
    static let hints = inkShades(0.68, 0.60, contrast: (0.86, 0.82))
    /// Hints: >= 4.5:1 on every light surface (white 5.3, glass ECECEC 4.9, green well 4.9) and dark (5.5 to 6.1).
    static let ink3 = Color(nsColor: hints.color)
    // Surfaces
    static let hair = edge(hex(inkL, 0.10), NSColor(white: 1, alpha: 0.10))
    static let fill = whiteA(0.045, 0.055)
    static let fill2 = whiteA(0.075, 0.095)
    static let fill3 = whiteA(0.13, 0.16)
    // Akzent
    static let accent = dynamic(light: hex(0x005BCD), dark: hex(0x80B8FF))
    static let accentFill = dynamic(light: hex(0x005BCD), dark: hex(0x1F6FE0))
    static let accentPress = dynamic(light: hex(0x0049A6), dark: hex(0x2B7CF0))
    static let accentTint = dynamic(light: hex(0x005BCD, 0.10), dark: hex(0x80B8FF, 0.14))
    // Zustand
    static let ok = dynamic(light: hex(0x0D712C), dark: hex(0x45D97F))
    static let okTint = dynamic(light: hex(0x0D712C, 0.11), dark: hex(0x45D97F, 0.14))
    static let need = dynamic(light: hex(0x8A4600), dark: hex(0xFFB340))
    static let needTint = dynamic(light: hex(0xFF9F0A, 0.17), dark: hex(0xFF9F0A, 0.12))
    // Same red as the figure's sad face (MarkPalette.destructive), so face and sign match.
    static let bad = dynamic(light: hex(0xC4001D), dark: hex(0xF89DA4))
    static let badTint = dynamic(light: hex(0xC4001D, 0.10), dark: hex(0xF89DA4, 0.14))
    // Calm chat surfaces. Color marks interaction, not the whole work area. Dark is almost black, like Pippa Island:
    // the window and the island read as one thing, and the blue of her mark stands out.
    static let chatTint = dyn(hex(0xFCFBF9, 1), hex(0x0B0B0C, 1))
    /// The conversation list and "About this answer" in dark: a step deeper than the chat. Light keeps the system's own.
    static let sideTint = dynamic(light: .clear, dark: hex(0x050506))
    // Neutral like the window around it: a blue cast here made the composer, step chips and receipts look bluish.
    static let chatCard = dynamic(light: hex(0xFFFFFF), dark: hex(0x17171A))
    /// Code blocks and table heads: neutral like the cards (the old blue cast is gone).
    static let chatInset = dynamic(light: hex(0xF3F2EF), dark: hex(0x121214))
    static let chatUser = dynamic(light: hex(0xEEEDEA), dark: hex(0x1F1F23))
    // Surface edges and row states (T3-style: hairlines, not borders; hover is a quiet fill, never a border colour).
    /// The 1 pt edge of a raised surface.
    static let hairline = edge(hex(0x000000, 0.08), NSColor(white: 1, alpha: 0.09))
    /// The 1 pt edge of a raised surface while hovered or focused.
    static let hairlineLifted = edge(hex(0x000000, 0.14), NSColor(white: 1, alpha: 0.16))
    /// Light catching the top edge of a raised surface in dark mode.
    static let topLight = dynamic(light: .clear, dark: NSColor(white: 1, alpha: 0.04))
    static let rowHover = whiteA(0.045, 0.055)
    static let rowSelected = dynamic(light: hex(0xFFFFFF), dark: NSColor(white: 1, alpha: 0.08))
    /// Send with nothing to send, and the Stop disc: a quiet grey circle.
    static let sendDisabled = whiteA(0.12, 0.12)

    // Motion: short and soft. Things leave faster than they arrive, and what the person reads never bounces.

    /// The curves themselves. Views use the tokens below, which stand still with Reduce Motion on; the island, which has
    /// its own switch, and a plain crossfade take them from here.
    enum Curve {
        static let arrive = Animation.spring(response: 0.32, dampingFraction: 0.86)
        static let leave = Animation.easeOut(duration: 0.14)
        /// Without overshoot, because text moves along.
        static let move = Animation.spring(response: moveDuration, dampingFraction: 1)
        /// `move` for an animation the window server runs by itself (`CASpringAnimation`).
        static let moveDuration = 0.32
        static let press = Animation.timingCurve(0.24, 1, 0.4, 1, duration: 0.125)
        static let stream = Animation.easeOut(duration: 0.2)
        static let message = Animation.spring(response: 0.42, dampingFraction: 0.82)
        /// One thing turns into another in the same place. Not a movement: it stays with Reduce Motion.
        static let fade = Animation.easeOut(duration: 0.2)
        /// A ring that turns for as long as something runs.
        static let spin = Animation.linear(duration: 0.85).repeatForever(autoreverses: false)
        /// A level that follows a voice.
        static let level = Animation.linear(duration: 0.05)
    }

    @MainActor static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    /// Something appears (a drawer, a button, an expanded list).
    @MainActor static var arrive: Animation? { reduceMotion ? nil : Curve.arrive }
    /// Something goes away.
    @MainActor static var leave: Animation? { reduceMotion ? nil : Curve.leave }
    /// Something on screen changes its place or size (a tab's highlight, a panel's height, scrolling to the end).
    @MainActor static var move: Animation? { reduceMotion ? nil : Curve.move }
    /// The answer to the pointer or a key: hover, press, focus, a changed state in place.
    @MainActor static var press: Animation? { reduceMotion ? nil : Curve.press }
    /// `press` under its first name.
    @MainActor static var quick: Animation? { press }
    /// Words, seconds and progress coming in while Pippa works.
    @MainActor static var stream: Animation? { reduceMotion ? nil : Curve.stream }
    /// A new question or the start of an answer settles into the conversation: a soft spring, a few points up.
    @MainActor static var message: Animation? { reduceMotion ? nil : Curve.message }
    /// Cards under an answer follow each other by this much.
    static let stagger: Double = 0.06
    /// How far a message or card travels while it arrives.
    static let arrivalOffset: CGFloat = 8

    /// Liquid Glass. Snapshots turn it off: drawing a window into an image can't show glass (a tinted one blanks the
    /// whole view), so they show solid surfaces instead.
    @MainActor static var drawsGlass = true

    /// Subtle semantic color pairs reserved for Welcome and Routine discovery cards (transcript cards stay calm & neutral).
    enum DiscoveryTint: Sendable {
        case calendar
        case mail
        case document
        case pdf
        case neutral

        var foreground: Color {
            switch self {
            case .calendar: Theme.dynamic(light: Theme.hex(0xC9352B), dark: Theme.hex(0xFF7B72))
            case .mail: Theme.dynamic(light: Theme.hex(0x1D5FD6), dark: Theme.hex(0x7AB2FF))
            case .document: Theme.dynamic(light: Theme.hex(0xB25E00), dark: Theme.hex(0xFFB85C))
            case .pdf: Theme.dynamic(light: Theme.hex(0x0E7C7B), dark: Theme.hex(0x52D1CC))
            case .neutral: Theme.accent
            }
        }

        var background: Color {
            switch self {
            case .calendar: Theme.dynamic(light: Theme.hex(0xC9352B, 0.10), dark: Theme.hex(0xFF7B72, 0.14))
            case .mail: Theme.dynamic(light: Theme.hex(0x1D5FD6, 0.10), dark: Theme.hex(0x7AB2FF, 0.14))
            case .document: Theme.dynamic(light: Theme.hex(0xB25E00, 0.11), dark: Theme.hex(0xFFB85C, 0.14))
            case .pdf: Theme.dynamic(light: Theme.hex(0x0E7C7B, 0.10), dark: Theme.hex(0x52D1CC, 0.14))
            case .neutral: Theme.accentTint
            }
        }
    }
}

/// The chat's type scale: the system font at fixed sizes, like the rest of macOS. Numbers that change (seconds,
/// percentages, counts) add `.monospacedDigit()` so they don't jitter. Reading text stays SF Pro; only titles and
/// numbers that stand alone are SF Pro Rounded.
enum Typo {
    /// The welcome's question.
    static let title = Font.system(size: 22, weight: .semibold, design: .rounded)
    /// Card and section titles.
    static let headline = Font.system(size: 14.5, weight: .semibold, design: .rounded)
    /// A number that stands alone as a label ("38 % full", "42 %"): rounded, with digits of equal width.
    static let figure = Font.system(size: 12, weight: .medium, design: .rounded).monospacedDigit()
    /// Questions and answers.
    static let body = Font.system(size: 14)
    /// Controls, rows and secondary text.
    static let callout = Font.system(size: 13)
    static let footnote = Font.system(size: 12)
    static let caption = Font.system(size: 11)
    static let code = Font.system(size: 12.5, design: .monospaced)
    /// Extra space between the lines of reading text.
    static let reading: CGFloat = 5

    /// Headings in an answer: clear steps above the 14 pt body, so a heading never reads like bold body text.
    static func heading(_ level: Int) -> Font {
        .system(size: level <= 1 ? 20 : level == 2 ? 17 : 14.5, weight: .semibold)
    }
}

/// Corner radii, from the innermost chip to the composer.
enum Radius {
    static let inner: CGFloat = 4
    static let row: CGFloat = 6
    static let control: CGFloat = 8
    static let card: CGFloat = 12
    /// The setup card, the drop target and the composer's file drawer.
    static let panel: CGFloat = 16
    static let bubble: CGFloat = 18
    static let chat: CGFloat = 20
}

/// Spacing steps.
enum Space {
    static let xxs: CGFloat = 2
    static let xs: CGFloat = 4
    static let s: CGFloat = 6
    static let m: CGFloat = 8
    static let ml: CGFloat = 10
    static let l: CGFloat = 12
    /// The inner padding of every card: the header, its rows and its footer start here.
    static let card: CGFloat = 14
    static let xl: CGFloat = 16
    static let xxl: CGFloat = 20
    static let x3: CGFloat = 24
    static let x4: CGFloat = 32
}

/// Widths of the chat window's parts. (Not SwiftUI's `Layout` protocol: that one is `SwiftUI.Layout` here.)
enum Layout {
    /// The reading column of the conversation and the composer.
    static let column: CGFloat = 736
    /// Space left and right of the column.
    static let gutter: CGFloat = 20
    static let sidebarIdeal = PanelRoom.list
    /// Cards, receipts and questions share the column's left and right edge.
    static let cardMax = column
}

extension Font {
    /// The card views' text style: system font at a fixed size.
    static func scaled(size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        .system(size: size, weight: weight, design: design)
    }
}

extension View {
    /// The frame of a result card under an answer.
    func resultCard() -> some View {
        frame(maxWidth: Layout.cardMax, alignment: .leading).raised(Radius.card)
    }

    /// A raised surface: the card colour, a 1 pt hairline inside the edge and a soft shadow. `lifted` (hover, focus)
    /// deepens the shadow and uses a crisper single-pass hairline.
    func raised(_ radius: CGFloat, lifted: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background(Theme.chatCard, in: shape)
            .overlay {
                shape.strokeBorder(lifted ? Theme.hairlineLifted : Theme.hairline, lineWidth: 1)
                    .overlay { shape.strokeBorder(LinearGradient(colors: [Theme.topLight, .clear], startPoint: .top, endPoint: .center), lineWidth: 1) }
                    .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(lifted ? 0.10 : 0.05), radius: lifted ? 12 : 6, y: lifted ? 4 : 2)
    }

    /// A floating control or bar (the composer, Send, "Jump to the latest"): Liquid Glass, reacting to the pointer when
    /// `interactive`; the raised card surface in snapshots. Content (answers, cards, tables) stays on solid surfaces,
    /// where it reads best.
    @ViewBuilder func glass(_ radius: CGFloat, interactive: Bool = false, lifted: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if Theme.drawsGlass {
            glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
                .overlay {
                    if lifted {
                        shape.strokeBorder(Theme.accent.opacity(0.32), lineWidth: 1)
                            .allowsHitTesting(false)
                    }
                }
        } else {
            raised(radius, lifted: lifted)
        }
    }

    /// The bar under a list at the window's side. It has no ground of its own: `.bar` is white beside the grey of a sidebar.
    /// What scrolls under it fades out.
    @ViewBuilder func bottomBar<Bar: View>(@ViewBuilder _ bar: () -> Bar) -> some View {
        if Theme.drawsGlass { safeAreaBar(edge: .bottom, spacing: 0, content: bar).scrollEdgeEffectStyle(.hard, for: .bottom) }
        else { safeAreaInset(edge: .bottom, spacing: 0, content: bar) }
    }

    /// Pictures without system glass can't show that fading, so the bar gets the list's colour there.
    @ViewBuilder func barGround() -> some View {
        if Theme.drawsGlass { self } else { background { Rectangle().fill(Color(nsColor: Theme.chatTint)).overlay(Theme.sideTint) } }
    }

    /// A round glass button filled with a colour (Send), or `fallback` drawn as a plain circle in snapshots.
    @ViewBuilder func glassCircle(tint: Color?, fallback: Color) -> some View {
        if Theme.drawsGlass {
            glassEffect(.regular.tint(tint).interactive(), in: Circle())
        } else {
            background(fallback, in: Circle())
        }
    }

    /// A soft band of light that sweeps across the text again and again while `active`: what Pippa is doing right now.
    /// The text keeps its own colour underneath; with Reduce Motion it stays still.
    func shimmers(_ active: Bool) -> some View {
        modifier(Shimmer(active: active))
    }

    /// Fades in and rises a few points the first time it appears while `active`; with Reduce Motion it is simply there.
    func arrives(_ active: Bool, delay: Double = 0) -> some View {
        modifier(Arrival(active: active, delay: delay))
    }
}

private struct Shimmer: ViewModifier {
    var active: Bool
    /// One sweep and a short rest, in seconds. 30 frames a second are smooth for a soft band and leave the Mac to the AI.
    private let period = 2.0

    func body(content: Content) -> some View {
        // The condition sits inside the overlay, so the text keeps its identity (and its crossfade) when it turns on or off.
        content.overlay {
            if active && !Theme.reduceMotion {
                TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
                    // The band's centre runs from left of the text to right of it, then rests outside until the next sweep.
                    let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period) / period
                    let centre = -0.3 + phase * 1.9
                    LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: Theme.ink, location: 0.5), .init(color: .clear, location: 1)],
                                   startPoint: UnitPoint(x: centre - 0.3, y: 0.5), endPoint: UnitPoint(x: centre + 0.3, y: 0.5))
                        .mask(content)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
    }
}

private struct Arrival: ViewModifier {
    var active: Bool
    var delay: Double
    private let shownState = State(initialValue: false)

    func body(content: Content) -> some View {
        let hidden = active && !shownState.wrappedValue
        content
            .opacity(hidden ? 0 : 1)
            .offset(y: hidden ? Theme.arrivalOffset : 0)
            .onAppear {
                // Already on screen when it turns active later: it stays visible, it never hides again.
                guard active else { shownState.wrappedValue = true; return }
                withAnimation(Theme.message?.delay(delay)) { shownState.wrappedValue = true }
            }
    }
}
