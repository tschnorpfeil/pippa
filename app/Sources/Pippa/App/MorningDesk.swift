import AppKit
import PippaCore

/// For You's "Today" while it is on screen: which item is in hand, what a key does with it, and what can be taken back.
@MainActor
final class MorningDesk: ObservableObject {
    /// What the person just did, for the line that offers Undo.
    struct Receipt: Identifiable {
        enum Kind: Equatable { case done, later(Date), hidden }
        let kind: Kind
        let answer: ProactivityCoordinator.Answer
        var id: UUID { answer.id }
        var title: String { answer.matter.title }
    }

    enum Key { case next, previous, main, done, later, undo }

    /// The item keys act on. `nil`: the first one.
    @Published private(set) var picked: UUID?
    @Published private(set) var receipt: Receipt?
    /// The store did not take the last answer; the item is back.
    @Published private(set) var failed = false

    /// How long Undo stands there. ⌘Z works for as long as the page is open.
    static let undoTime: Duration = .seconds(8)

    private let coordinator: ProactivityCoordinator
    private let now: () -> Date
    private let calendar: () -> Calendar
    private var receipts: [Receipt] = []
    private var hiding: Task<Void, Never>?

    init(coordinator: ProactivityCoordinator = .shared, now: @escaping () -> Date = { Date() }, calendar: @escaping () -> Calendar = { .autoupdatingCurrent }) {
        self.coordinator = coordinator; self.now = now; self.calendar = calendar
    }

    var page: MorningPage { MorningPage(coordinator.openMatters) }
    var current: ProactiveMatter? {
        let all = page.all
        return all.first { $0.id == picked } ?? all.first
    }
    var laterChoices: [LaterChoice] { LaterChoice.choices(now: now(), calendar: calendar()) }

    func pick(_ id: UUID) { picked = id }

    // MARK: Answers

    func done(_ matter: ProactiveMatter) { answered(matter, .done) { coordinator.markDone(matter, surface: .panel) } }
    func hide(_ matter: ProactiveMatter) { answered(matter, .hidden) { coordinator.dismissMatter(matter, surface: .panel) } }

    func later(_ matter: ProactiveMatter, _ choice: LaterChoice? = nil) {
        guard let date = (choice ?? laterChoices.first)?.date else { return }
        answered(matter, .later(date)) { coordinator.snooze(matter, until: date, surface: .panel) }
    }

    private func answered(_ matter: ProactiveMatter, _ kind: Receipt.Kind, _ act: () -> ProactivityCoordinator.Answer) {
        // The next one moves up into the hand, or the last one that is left.
        let all = page.all
        if let index = all.firstIndex(where: { $0.id == matter.id }) {
            picked = (all.dropFirst(index + 1).first ?? all.prefix(index).last)?.id
        }
        let made = Receipt(kind: kind, answer: act())
        receipts.append(made)
        failed = false
        show(made)
        guard !coordinator.isSnapshotMode else { return }
        Task { [weak self] in
            guard await made.answer.saved.value == nil, let self else { return }
            self.receipts.removeAll { $0.id == made.id }
            if self.receipt?.id == made.id { self.receipt = nil }
            self.failed = true
        }
    }

    func undo() {
        guard let last = receipts.popLast() else { return }
        receipt = nil
        picked = last.answer.matter.id
        coordinator.takeBack(last.answer)
    }

    private func show(_ made: Receipt) {
        receipt = made
        hiding?.cancel()
        // With VoiceOver it stays until the next one: eight seconds are not enough to get there.
        guard !NSWorkspace.shared.isVoiceOverEnabled else { return }
        hiding = Task { [weak self] in
            try? await Task.sleep(for: Self.undoTime)
            guard !Task.isCancelled, let self, self.receipt?.id == made.id else { return }
            self.receipt = nil
        }
    }

    /// Off the page nothing is taken back any more: ⌘Z then belongs to what the person types.
    func leave() {
        hiding?.cancel()
        receipts = []; receipt = nil; failed = false; picked = nil
    }

    // MARK: Keys

    /// `main`: what Return does with the item in hand. Returns whether the key did something.
    func press(_ key: Key, main: (ProactiveMatter) -> Void) -> Bool {
        if key == .undo {
            guard !receipts.isEmpty else { return false }
            undo()
            return true
        }
        let all = page.all
        guard let current, let index = all.firstIndex(where: { $0.id == current.id }) else { return false }
        switch key {
        case .next: picked = all[min(index + 1, all.count - 1)].id
        case .previous: picked = all[max(index - 1, 0)].id
        case .main: main(current)
        case .done: done(current)
        case .later: later(current)
        case .undo: break
        }
        return true
    }

    /// Plain keys as on a mail list: arrows, Return, E or ⌫ for done, L for later, ⌘Z.
    static func key(for event: NSEvent) -> Key? {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let letter = event.charactersIgnoringModifiers?.lowercased()
        if flags == .command { return letter == "z" ? .undo : nil }
        guard flags.isEmpty else { return nil }
        switch event.keyCode {
        case 125: return .next
        case 126: return .previous
        case 36, 76: return .main
        case 51: return .done
        default: return letter == "e" ? .done : letter == "l" ? .later : nil
        }
    }
}
