import CoreGraphics
import Foundation

/// What was seen and allowed in the running answer. A new answer starts with nothing: no app allowed, no element known.
public final class AppUseSession: @unchecked Sendable {
    /// What the person allowed for one app until the answer ends.
    enum Grant { case nothing, look, steps }

    private let lock = NSLock()
    private var turn: UUID?
    private var grants: [String: Grant] = [:]
    /// Steps of hers per app that Undo has not taken back yet.
    private var own: [String: Int] = [:]
    /// The window as it was read, for comparing, and as anyone else may see it (`AppUseTextResolving.clean`).
    private var view: (read: AppWindowView, shown: AppWindowView)?
    private var refs: [(ref: String, handle: AppHandle)] = []
    /// Counts on for as long as Pippa runs, so a ref never comes to mean another element.
    private var counter = 0
    private var app: AppUseApp?

    /// One step at a time, also when a script asks for several at once.
    let line = AppUseLine()

    public init() {}
    /// The app's own: one person, one running answer.
    public static let shared = AppUseSession()

    /// The app of the running answer: for the step labels, and for a look without a name.
    public var appName: String? { current.map { AppUseText.line($0.name, 40) } }
    var current: AppUseApp? { lock.withLock { app } }

    /// Without an answer (`nil`) nothing is remembered from one call to the next.
    func begin(_ turn: UUID?) {
        lock.withLock {
            guard turn == nil || self.turn != turn else { return }
            self.turn = turn; grants = [:]; own = [:]; view = nil; refs = []; app = nil
        }
    }

    func grant(_ app: AppUseApp) -> Grant { lock.withLock { grants[app.identity] ?? .nothing } }

    func allow(_ app: AppUseApp, _ grant: Grant) {
        lock.withLock { if turn != nil, grants[app.identity] != .steps { grants[app.identity] = grant } }
    }

    /// How often Undo in this app can only take back what she did in this answer. More would be the person's own work.
    func undos(_ app: AppUseApp) -> Int { lock.withLock { own[app.identity] ?? 0 } }

    /// After a step that reached the app. `undone`: it was Undo itself.
    func count(_ app: AppUseApp, undone: Bool) {
        lock.withLock { if turn != nil { own[app.identity] = max(0, (own[app.identity] ?? 0) + (undone ? -1 : 1)) } }
    }

    /// A look: every ref is new, so a ref belongs to one look and what came after its steps.
    func see(_ view: AppWindowView, shown: AppWindowView) {
        lock.withLock { refs = []; adopt(view, shown) }
    }

    /// After a step: an element that is still there keeps its ref, a new one gets a new ref, a gone one loses it.
    func update(_ view: AppWindowView, shown: AppWindowView) {
        lock.withLock { adopt(view, shown) }
    }

    private func adopt(_ view: AppWindowView, _ shown: AppWindowView) {
        self.view = (view, shown); app = view.app
        let known = Dictionary(refs.map { ($0.handle, $0.ref) }, uniquingKeysWith: { first, _ in first })
        var seen: Set<AppHandle> = []
        refs = (view.elements.filter { !$0.can.isEmpty }.map(\.handle) + (view.menus.isEmpty ? [] : [AppUseSession.menuBar])).compactMap { handle in
            guard seen.insert(handle).inserted else { return nil }
            if let ref = known[handle] { return (ref, handle) }
            counter += 1
            return ("@a\(counter)", handle)
        }
    }

    /// Nothing seen counts any more: after a step whose outcome is unclear, or a window that is gone.
    func forget() { lock.withLock { view = nil; refs = [] } }

    func ref(_ handle: AppHandle) -> String? { lock.withLock { refs.first { $0.handle == handle }?.ref } }

    /// What a ref stands for: the element and its window as read, and the same two for everyone else's eyes.
    struct Seen { var element: AppElement; var view: AppWindowView; var shown: AppElement; var shownView: AppWindowView }

    func seen(_ ref: String) -> Seen? {
        lock.withLock {
            guard let view, let handle = refs.first(where: { $0.ref == ref })?.handle else { return nil }
            func find(_ view: AppWindowView) -> AppElement? { handle == Self.menuBar ? Self.menuBarElement : view.elements.first { $0.handle == handle } }
            guard let element = find(view.read), let shown = find(view.shown) else { return nil }
            return Seen(element: element, view: view.read, shown: shown, shownView: view.shown)
        }
    }

    /// The menu bar is not in the window; its items are looked up by name.
    static let menuBar = AppHandle(AnyHashable("menu bar"))
    static let menuBarElement = AppElement(handle: menuBar, role: .menuBar, name: "", can: [.pick])
}

/// Lets one call through at a time, in order.
actor AppUseLine {
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func enter() async {
        if !busy { busy = true; return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func leave() {
        if waiting.isEmpty { busy = false } else { waiting.removeFirst().resume() }
    }
}

// MARK: - What the person sees

/// The frame, the line and Stop (`AppUsePresenter` in the app). Without a stage Pippa does not act in any app:
/// nobody could see or stop her.
public protocol AppUseStaging: Sendable {
    func show(_ moment: AppUseMoment) async
    /// Right before a step. Waits while the person uses the app. `answered`: they just said yes to exactly this step, so
    /// what they did in the app before that does not count.
    func admit(_ app: AppUseApp, answered: Bool) async -> AppUseAdmission
    /// The same question without waiting, from any thread: asked inside a step, right before every single action.
    func standing(_ app: AppUseApp) -> AppUseAdmission
}

public enum AppUseAdmission: Sendable, Equatable {
    case go
    /// The person uses the app themselves and did not let her go on.
    case paused
    case stopped
}

/// What Pippa is doing, for the line beside the frame. Never holds the text she types.
public struct AppUseMoment: Sendable, Equatable {
    public enum Phase: Sendable, Equatable { case looking, asking, acting, done }
    public var phase: Phase
    public var app: AppUseApp
    public var kind: AppStepKind?
    public var role: AppRole?
    /// The element's name or menu path, already harmless and short.
    public var label: String
    /// The element on screen, from the top left of the main display.
    public var frame: CGRect?
    /// The person just answered Pippa's card, so bringing the app forward takes nothing out of their hands.
    public var answered: Bool

    public init(phase: Phase, app: AppUseApp, kind: AppStepKind? = nil, role: AppRole? = nil, label: String = "", frame: CGRect? = nil,
                answered: Bool = false) {
        self.phase = phase; self.app = app; self.kind = kind; self.role = role; self.label = label; self.frame = frame; self.answered = answered
    }
}

/// The question before a step, built by Pippa from what macOS reports and the exact values of the step.
public struct AppUseCard: Sendable, Equatable {
    public var title: String
    public var message: String
    /// The yes for this once, where it is not "Allow".
    public var allow: String?
    /// "Allow in Numbers for This Answer". `nil`: this step asks every time.
    public var standing: String?

    public init(title: String, message: String, allow: String? = nil, standing: String?) {
        self.title = title; self.message = message; self.allow = allow; self.standing = standing
    }
}

/// The same three answers as on a card of the browser.
public typealias AppUseAnswer = BrowserClickAnswer
