import AppKit
import Combine
import PippaCore

/// The start page's day and the one quiet offer to make a routine of a repeated question, wired to the rest of the app.
/// Until `start` it reads nothing and counts nothing: snapshots, checks and `--ask` draw and send without it.
@MainActor
final class TodayModel: ObservableObject {
    static let shared = TodayModel()

    /// A question the person asked on three separate days, in the conversation where it came up.
    struct RoutineOffer: Equatable {
        let question: String
        let schedule: ProactiveSchedule
        let conversation: String
    }

    let day: DayModel
    @Published private(set) var settings: TodaySettings
    @Published private(set) var offer: RoutineOffer?

    private let directory: URL
    private let learned: LearnedQuestions
    private let coordinator: ProactivityCoordinator
    private let chat: ChatModel
    /// The chat window is where the person looks: an offer nobody sees would be used up.
    private let isInFront: () -> Bool
    private let now: () -> Date
    private var isStarted = false
    private var waiting: (offer: LearnedQuestions.Offer, conversation: String)?
    /// What For You put into the field this session. Those are Pippa's words, not a habit.
    private var preparedPrompts: Set<String> = []
    private var watches: Set<AnyCancellable> = []

    init(day: DayModel = DayModel(source: SystemDaySource(), language: RoutineUI.language), directory: URL = PiSession.settingsDirectory,
         key: any LearnedQuestionKey = KeychainQuestionKey(), coordinator: ProactivityCoordinator = .shared, chat: ChatModel = .shared,
         isInFront: @escaping () -> Bool = { ChatWindow.shared.isKey }, now: @escaping () -> Date = { Date() }) {
        let settings = PippaSettings.load(from: directory).today ?? TodaySettings()
        self.day = day; self.directory = directory; self.settings = settings
        self.coordinator = coordinator; self.chat = chat; self.isInFront = isInFront; self.now = now
        learned = LearnedQuestions(baseDirectory: directory, key: key, isOn: settings.learnsRoutines)
    }

    /// At launch, before the window shows: the page then has its final layout from the first frame.
    func start() {
        guard !isStarted else { return }
        isStarted = true
        coordinator.$settings.combineLatest(coordinator.$openMatters, $settings).sink { [day] calm, matters, settings in
            day.update(choice: settings.showsDay, calmNotices: calm.enabled, matters: calm.enabled ? matters : [])
        }.store(in: &watches)
        let ai = SettingsModel.shared
        ai.$inferenceSettings.combineLatest(ai.$activeDestination).sink { [day] settings, destination in
            day.update(suggests: !settings.isRestrictedOnline(destination))
        }.store(in: &watches)
        // The moments an offer can be seen: the answer is there, its conversation is back, the window is in front.
        let window = NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification).map { _ in () }
        chat.$isAnswering.map { _ in () }.merge(with: chat.$currentID.map { _ in () }, window)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in MainActor.assumeIsolated { self?.offerIfSeen() } }.store(in: &watches)
        chat.onSend = { [weak self] in self?.sent($0, withFiles: $1, opensConversation: $2, in: $3) }
        NotificationCenter.default.publisher(for: .NSCalendarDayChanged).map { _ in () }.prepend(())
            .sink { [learned, now] in
                let now = now()
                Task { await learned.tidy(now: now, calendar: .autoupdatingCurrent) }
            }.store(in: &watches)
        day.start()
    }

    // MARK: Choices

    func setShowsDay(_ on: Bool) { change { $0.showsDay = on } }

    func setLearnsRoutines(_ on: Bool) {
        change { $0.learnsRoutines = on }
        if !on { waiting = nil; offer = nil }
        if isStarted { learned.setOn(on) }
    }

    private func change(_ change: (inout TodaySettings) -> Void) {
        change(&settings)
        guard isStarted else { return }
        do { try settings.save(to: directory) } catch { DiagnosticsLog.shared.event("heute-speichern-fehler", [:]) }
    }

    // MARK: A question that comes back

    /// For You put this question into the field.
    func prepared(_ prompt: String) {
        if isStarted { preparedPrompts.insert(QuestionDigest.normalize(prompt)) }
    }

    /// The person sent a message. Only one that opens a conversation counts: later ones lean on what was said before.
    func sent(_ text: String, withFiles: Bool, opensConversation: Bool, in conversation: String) {
        guard isStarted else { return }
        if offer?.conversation == conversation { offer = nil }
        guard settings.learnsRoutines, opensConversation, !withFiles, !isNoHabit(text) else { return }
        let now = now()
        Task {
            guard let found = await learned.asked(text, at: now, calendar: .autoupdatingCurrent), settings.learnsRoutines else { return }
            waiting = (found, conversation)
            offerIfSeen()
        }
    }

    private func isNoHabit(_ text: String) -> Bool {
        let normal = QuestionDigest.normalize(text)
        // About whatever is open right now, or in the person's own words already a routine.
        let open = [T("Summarize the email I have open in Mail and tell me if anything needs a reply.", table: "Island"),
                    T("Summarize the web page I have open in Safari.", table: "Island")]
        return preparedPrompts.contains(normal) || open.contains { QuestionDigest.normalize($0) == normal }
            || RoutineNaturalLanguageParser.looksLikeRoutineRequest(text)
            || coordinator.routines.contains { QuestionDigest.normalize($0.instruction) == normal }
    }

    /// Written down as offered first, then shown: whatever happens next, it never comes a second time.
    private func offerIfSeen() {
        guard let (found, conversation) = waiting, offer == nil, !chat.isAnswering, chat.currentID == conversation, isInFront(),
              let answer = chat.current?.messages.last, answer.role == .assistant, answer.error == nil, answer.stopped != true else { return }
        waiting = nil
        Task {
            guard await learned.settle(found), settings.learnsRoutines else { return }
            offer = RoutineOffer(question: found.question, schedule: found.schedule, conversation: conversation)
        }
    }

    func closeOffer() { offer = nil }

    /// Snapshots: this offer, without a count behind it.
    func showForSnapshot(settings: TodaySettings = TodaySettings(), offer: RoutineOffer? = nil) {
        self.settings = settings
        self.offer = offer
    }
}
