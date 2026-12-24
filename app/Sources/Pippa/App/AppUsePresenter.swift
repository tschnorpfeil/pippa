import AppKit
import PiRPC
import PippaCore
import SwiftUI

/// What the person sees while Pippa works in another app: a frame around the element in use, one line with what she
/// does, and Stop. It also keeps the person first: Esc stops her, and their own mouse or keyboard in that app pauses her.
///
/// Neither window ever takes the keyboard. The frame lets every click through; the line stands beside the element.
@MainActor
final class AppUsePresenter: ObservableObject {
    static let shared = AppUsePresenter()

    @Published private(set) var moment: AppUseMoment?
    /// The person used the app themselves since the last step they allowed.
    @Published private(set) var paused = false

    /// How long a step waits for Continue before the answer goes on without it.
    static let patience: Duration = .seconds(120)

    /// Read inside a step, from any thread, right before every action (`AppUseStage.standing`).
    nonisolated static let gate = AppUseGate()

    private var frame: AppUseOverlayPanel?
    private var pill: AppUseOverlayPanel?
    /// The element in its window, and where it is now (from the top left of the main display). `nil`: no frame.
    private var anchor: AppUseAnchor?
    private(set) var element: CGRect?
    private var following: Timer?
    /// Checks replace it with invented windows.
    var windows: () -> [AppUseWindow] = AppUseWindow.onScreen
    private var monitors: [Any] = []
    private var waiting: (id: UUID, done: CheckedContinuation<AppUseAdmission, Never>)?
    /// Nothing is shown and no step starts outside a running answer. Checks and snapshots replace it.
    var isAnswering: () -> Bool = { PippaMCPService.isTurnLive }
    /// `false` for snapshots and checks: no window, no event monitor.
    var isLive = true

    func show(_ next: AppUseMoment) {
        guard isAnswering() else { return }
        if moment == nil { watch() }
        withAnimation(Theme.quick) { moment = next }
        if next.answered, next.phase != .done { bringForward(next.app) }
        let now = windows()
        anchor = next.frame.flatMap { AppUseAnchor($0, of: next.app, in: now) }
        element = anchor?.place(in: now, except: own)
        place()
        follow(every: anchor == nil ? nil : 0.12)
        if next.phase == .acting || next.phase == .looking { announce(AppUseWords.sentence(next, paused: false)) }
    }

    /// Right before a step. While the person uses the app she waits for Continue, Stop or the end of the answer.
    func admit(_ app: AppUseApp, answered: Bool) async -> AppUseAdmission {
        guard isAnswering() else { return .stopped }
        // They just said yes to exactly this step: what they did in the app before that is part of the question.
        if answered { setPaused(false) }
        guard paused else { Self.gate.set(.go); return .go }
        waiting?.done.resume(returning: .paused)
        let id = UUID()
        return await withCheckedContinuation { done in
            waiting = (id, done)
            Task { [weak self] in
                try? await Task.sleep(for: Self.patience)
                if self?.waiting?.id == id { self?.release(.paused) }
            }
        }
    }

    /// "Continue" on the line.
    func proceed() {
        setPaused(false)
        if waiting != nil { Self.gate.set(.go) }
        release(.go)
    }

    /// Stop on the line, or Esc: the same Stop as in the chat.
    func stop() {
        end()
        ChatModel.shared.stopActiveWork()
    }

    /// The answer is over, stopped, or the switch was turned off.
    func end() {
        Self.gate.set(.stopped)
        release(.stopped)
        follow(every: nil)
        anchor = nil; element = nil
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        frame?.orderOut(nil); pill?.orderOut(nil)
        frame = nil; pill = nil
        moment = nil; paused = false
    }

    private func release(_ admission: AppUseAdmission) {
        waiting?.done.resume(returning: admission)
        waiting = nil
    }

    /// The person took the app back. Said at once, not only when she gets to her next step.
    func personUsesApp() {
        guard moment != nil, !paused else { return }
        setPaused(true)
        if let moment { announce(AppUseWords.sentence(moment, paused: true)) }
    }

    private func setPaused(_ on: Bool) {
        // First of all: a step that is under way asks here before its next action.
        if on { Self.gate.set(.paused) }
        guard paused != on else { return }
        withAnimation(Theme.quick) { paused = on }
        place()
    }

    // MARK: The person's own events

    private func watch() {
        guard isLive, monitors.isEmpty else { return }
        let global = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]) { event in
            // Pippa's own named keys carry her mark.
            if event.type == .keyDown, event.cgEvent?.getIntegerValueField(.eventSourceUserData) == SystemAppOperator.keyMark { return }
            let escape = event.type == .keyDown && event.keyCode == 53, key = event.type == .keyDown
            MainActor.assumeIsolated { AppUsePresenter.shared.observed(escape: escape, key: key) }
        }
        // In Pippa's own windows Esc first belongs to an open question or sheet.
        let local = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 {
                MainActor.assumeIsolated {
                    if Approvals.shared.questions.isEmpty, event.window?.sheets.isEmpty != false, event.window?.sheetParent == nil { AppUsePresenter.shared.stop() }
                }
            }
            return event
        }
        monitors = [global, local].compactMap { $0 }
    }

    private func observed(escape: Bool, key: Bool) {
        guard let app = moment?.app else { return }
        if escape { return stop() }
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier == app.pid
        if key { if front { personUsesApp() }; return }
        let point = AppUsePlacement.flipped(CGRect(origin: NSEvent.mouseLocation, size: .zero), mainHeight: Self.mainHeight).origin
        guard let under = AppUseWindow.top(at: point, in: windows(), except: own) else { return }
        // Menus and the menu bar belong to the app in front.
        if under.pid == app.pid || (front && under.layer != 0) { personUsesApp() }
    }

    // MARK: Windows

    private static var mainHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }
    /// Pippa's two overlay windows.
    private var own: Set<Int> { Set([frame, pill].compactMap { $0?.windowNumber }) }

    /// The app's window moves, closes or goes to another Space while the frame stands: it goes along or goes away.
    private func follow(every interval: TimeInterval?) {
        following?.invalidate()
        following = nil
        guard isLive, let interval else { return }
        let timer = Timer(timeInterval: interval, repeats: true) { _ in MainActor.assumeIsolated { AppUsePresenter.shared.follow() } }
        RunLoop.main.add(timer, forMode: .common)
        following = timer
    }

    func follow() {
        let now = anchor?.place(in: windows(), except: own)
        guard now != element else { return }
        element = now
        place()
    }

    private func place() {
        guard isLive, let moment else { return }
        // The frame only where the element can be seen: over another window it would mark the wrong thing.
        let element = element.map { AppUsePlacement.flipped($0, mainHeight: Self.mainHeight) }
        if let element, !paused, moment.phase != .looking {
            let panel = frame ?? AppUseOverlayPanel(AppUseFrame(), clicks: false)
            frame = panel
            panel.setFrame(element.insetBy(dx: -AppUseFrame.margin, dy: -AppUseFrame.margin), display: true)
            panel.orderFrontRegardless()
        } else { frame?.orderOut(nil) }

        let panel = pill ?? AppUseOverlayPanel(AppUsePill(presenter: self), clicks: true)
        pill = panel
        panel.contentView?.layoutSubtreeIfNeeded()
        let size = panel.contentView?.fittingSize ?? .zero
        let screen = element.flatMap { element in NSScreen.screens.first { $0.frame.contains(CGPoint(x: element.midX, y: element.midY)) } } ?? NSScreen.main ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else { return }
        panel.setFrame(AppUsePlacement.pill(size, beside: element, in: visible), display: true)
        panel.orderFrontRegardless()
    }

    /// Only right after the person pressed a button on Pippa's card: they asked to see it, and their hands are not in
    /// another app. Every other step leaves the app where it is.
    private func bringForward(_ app: AppUseApp) {
        guard isLive, NSApp.isActive, let running = NSRunningApplication(processIdentifier: app.pid), running.bundleIdentifier == app.bundleID else { return }
        NSApp.yieldActivation(to: running)
        running.activate(from: .current)
    }

    private func announce(_ text: String) {
        guard isLive, NSWorkspace.shared.isVoiceOverEnabled else { return }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }
}

/// A window above the other app that never becomes key or main, so whatever the person types goes on arriving there.
final class AppUseOverlayPanel: NSPanel {
    /// Stop works with the first click, although Pippa is not the active app.
    private final class Host<Content: View>: NSHostingView<Content> {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }

    init<Content: View>(_ content: Content, clicks: Bool) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
        canHide = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        ignoresMouseEvents = !clicks
        title = "Pippa"
        // The frame is a sign for the eye; the line says the same in words.
        if !clicks { setAccessibilityElement(false) }
        contentView = Host(rootView: content)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// `AppUseStaging` for the tool, on the main actor.
struct AppUseStage: AppUseStaging {
    func show(_ moment: AppUseMoment) async { await AppUsePresenter.shared.show(moment) }
    func admit(_ app: AppUseApp, answered: Bool) async -> AppUseAdmission { await AppUsePresenter.shared.admit(app, answered: answered) }
    func standing(_ app: AppUseApp) -> AppUseAdmission { AppUsePresenter.gate.standing }
}

/// Whether Pippa may act this very moment. Closed until a step was admitted, and again as soon as the person takes over.
final class AppUseGate: @unchecked Sendable {
    private let lock = NSLock()
    private var admission = AppUseAdmission.stopped
    var standing: AppUseAdmission { lock.withLock { admission } }
    func set(_ next: AppUseAdmission) { lock.withLock { admission = next } }
}

/// The app's side of `app_use`: which layer, who asks, what is shown.
@MainActor
enum AppUseWiring {
    /// PIPPA_DEMO=1 works in an invented app, never in a real one.
    static func operating() -> any AppOperating {
        ProcessInfo.processInfo.environment["PIPPA_DEMO"] == "1" ? DemoAppOperator() : SystemAppOperator()
    }

    static func configure(_ host: inout PippaMCPHost, asksForAccess: Bool) {
        let settings = PiSession.settingsDirectory
        host.appUseSession = .shared
        // The saved choice, read before every look and step: turning the switch off counts at once.
        host.appUseAllowed = { InferenceSettings.load(from: settings).appUse }
        host.appUseStage = AppUseStage()
        host.confirmAppUse = { card in await confirm(card, asksForAccess: asksForAccess) }
    }

    /// The question card in the chat or the island. `Pippa --ask` never shows it: the question counts as declined.
    static func confirm(_ card: AppUseCard, asksForAccess: Bool) async -> AppUseAnswer {
        let request = PiUIRequest(id: UUID().uuidString, method: "confirm", title: card.title, message: card.message,
                                  options: [card.decline, card.allow] + (card.standing.map { [$0] } ?? []))
        guard asksForAccess else {
            if case .headless(let declined) = PiSession.shared.interaction { declined(request) }
            return .no
        }
        return switch await Confirmations.ask(request) {
        case .confirmed(true): .once
        case .value(let chosen) where chosen == card.standing: .forThisAnswer
        default: .no
        }
    }
}
