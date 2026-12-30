import AppKit
import Combine
import IOKit.pwr_mgt
import PippaCore

extension ResultCard {
    /// Files this card finished, to drag out of the island, as long as they are there.
    var finishedFiles: [URL] {
        let files: [URL] = switch self {
        case .preparedFiles(let card): card.files
        case .savedDocument(let card) where card.undo == nil: [card.url]
        default: []
        }
        return files.filter { FileManager.default.fileExists(atPath: $0.path) }
    }
}

/// Gathers what `IslandActivity` chooses from: the next events, a finished file, and what fills the display. It reads the
/// calendar only for a person who shows their day on the start page, and never asks macOS for it.
@MainActor
final class IslandActivities: ObservableObject {
    static let shared = IslandActivities()

    private(set) var events: [IslandEvent] = []
    /// Events the person joined or put away: they stay away.
    private(set) var settledEvents: Set<String> = []
    private(set) var file: IslandActivity.Facts.File?

    /// Off: no event from the calendar shows in the island.
    @Published var showsEvents = Pippa.defaults.object(forKey: "islandShowsEvents") as? Bool ?? true {
        didSet { Pippa.defaults.set(showsEvents, forKey: "islandShowsEvents"); readEvents(); changed() }
    }
    /// Whether the closed island may name events, files, searches and notices. macOS has no way to tell an app that the screen is
    /// being shared or recorded, so it is off: closed, the island says what happens, and names come when it is opened.
    @Published var namesWhenClosed = Pippa.defaults.bool(forKey: "islandNamesWhenClosed") {
        didSet { Pippa.defaults.set(namesWhenClosed, forKey: "islandNamesWhenClosed"); changed() }
    }

    var source: any DaySource = SystemDaySource()
    /// The person's answer on the start page, `nil` before it.
    private var showsDay: Bool?
    private var choice: AnyCancellable?
    /// Something the island tells may have changed.
    var onChange: @MainActor () -> Void = {}
    private var observers: [NSObjectProtocol] = []
    private var wake: Timer?
    private var reread: Timer?
    private var lastRead = Date.distantPast
    private var reading: Task<Void, Never>?

    /// How often a read is repeated although nothing said that the calendar changed.
    private static let every: TimeInterval = 30 * 60

    func start() {
        guard observers.isEmpty else { return }
        // Posted by EventKit when any app changes the calendar. Not more than once a minute: a sync posts many.
        observers.append(NotificationCenter.default.addObserver(forName: Notification.Name("EKEventStoreChangedNotification"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.readSoon() }
        })
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.readEvents() }
        })
        // The answer there is, at once, then every new one.
        choice = TodayModel.shared.$settings.map(\.showsDay).removeDuplicates().sink { [weak self] in self?.showsDay = $0; self?.readEvents() }
    }

    private func readSoon() {
        let wait = max(1, 60 - Date().timeIntervalSince(lastRead))
        guard reread.map({ $0.fireDate > Date().addingTimeInterval(wait) }) ?? true else { return }
        schedule(in: wait)
    }

    private func schedule(in seconds: TimeInterval) {
        reread?.invalidate()
        reread = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.readEvents() } }
    }

    private func readEvents() {
        lastRead = Date()
        reading?.cancel()
        guard showsEvents, showsDay == true else {
            if !events.isEmpty { events = []; changed() }
            return
        }
        schedule(in: Self.every)
        reading = Task { [source, showsDay] in
            let found = await IslandEvent.next(from: source, showsDay: showsDay, now: Date(), calendar: .autoupdatingCurrent)
            guard !Task.isCancelled, found != events else { return }
            events = found
            settledEvents.formIntersection(found.map(\.id))
            changed()
        }
    }

    // MARK: What the person did with it

    func settle(_ event: IslandEvent) {
        settledEvents.insert(event.id)
        changed()
    }

    func finished(_ file: URL?) {
        self.file = file.map { .init(url: $0, finished: Date()) }
        changed()
    }

    /// The person has seen the file, or asked for something new.
    func fileSeen() { if file != nil { file = nil; changed() } }

    private func changed() { objectWillChange.send(); onChange() }

    /// Wakes the island when only time changes what it tells.
    func wakeUp(at date: Date?) {
        guard wake?.fireDate != date else { return }
        wake?.invalidate()
        wake = date.map { date in
            let timer = Timer(fire: date, interval: 0, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.wake = nil; self?.onChange() } }
            RunLoop.main.add(timer, forMode: .common)
            return timer
        }
    }

    /// Checks and snapshots only.
    func show(events: [IslandEvent] = [], file: IslandActivity.Facts.File? = nil) { self.events = events; self.file = file; settledEvents = [] }

    // MARK: What fills the display

    /// Checks only.
    var stageForCheck: IslandActivity.Stage? { didSet { stageChanged() } }
    private var stage = (at: Date.distantPast, screen: CGRect.zero, value: IslandActivity.Stage.desktop)

    /// Asked while the closed island wants to show something, at most every other second.
    func stage(on placement: IslandPlacement) -> IslandActivity.Stage {
        if let stageForCheck { return stageForCheck }
        let screen: CGRect, inset: CGFloat
        switch placement {
        case .notch(let housing, let frame): (screen, inset) = (frame, housing.height)
        case .menuBar(let anchor, _): (screen, inset) = (NSScreen.screens.first { $0.frame.contains(CGPoint(x: anchor.midX, y: anchor.midY - 1)) }?.frame ?? .zero, 0)
        }
        if stage.screen == screen, Date().timeIntervalSince(stage.at) < 2 { return stage.value }
        stage = (Date(), screen, Self.look(screen: screen, inset: inset))
        return stage.value
    }

    /// The front app or the Space changed: the next question looks again.
    func stageChanged() { stage.at = .distantPast }

    private static func look(screen: CGRect, inset: CGFloat) -> IslandActivity.Stage {
        let gone = !NSApplication.shared.currentSystemPresentationOptions.isDisjoint(with: [.fullScreen, .hideMenuBar, .autoHideMenuBar])
        guard IslandActivity.fills(otherWindows(), screen: screen, inset: inset, menuBarGone: gone) else { return .desktop }
        return keepsDisplayAwake() ? .film : .fullScreen
    }

    /// Frames of other apps' ordinary windows on screen. Frames need no permission; titles would.
    private static func otherWindows() -> [CGRect] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
              let top = NSScreen.screens.first?.frame.maxY else { return [] }
        let me = ProcessInfo.processInfo.processIdentifier
        return list.compactMap { info in
            guard (info[kCGWindowOwnerPID as String] as? Int32) != me, let layer = info[kCGWindowLayer as String] as? Int,
                  (0..<Int(CGWindowLevelForKey(.mainMenuWindow))).contains(layer), (info[kCGWindowAlpha as String] as? Double ?? 1) > 0.5,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary, let rect = CGRect(dictionaryRepresentation: bounds) else { return nil }
            return CGRect(x: rect.minX, y: top - rect.maxY, width: rect.width, height: rect.height)
        }
    }

    private static func keepsDisplayAwake() -> Bool {
        var found: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&found) == kIOReturnSuccess, let all = found?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return false }
        return IslandActivity.keepsDisplayAwake(Dictionary(all.map { ($0.int32Value, $1) }) { $0 + $1 }, front: NSWorkspace.shared.frontmostApplication?.processIdentifier)
    }
}
