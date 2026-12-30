import AppKit
import PippaCore

/// What Pippa Island says at a glance: one thing, chosen by `IslandActivity`, in a few words.
struct IslandStatus: Equatable {
    enum Tone: Equatable {
        case rest, working, needsYou, done, failed
        /// Something that can wait for a glance (an event, a finished file, a notice in For You), with its symbol.
        case notice(String)
    }

    var tone: Tone
    var label: String
    /// Download progress 0...1 while the AI loads.
    var progress: Double?
    /// A file is dragged over the island.
    var targeted = false
    /// Words of the answer are coming in: the mark becomes her handwriting (`Scribble`).
    var writing = false

    static let rest = IslandStatus(tone: .rest, label: "Pippa")

    /// Only rest leaves the notch empty (and the menu bar alone).
    var showsCompact: Bool { tone != .rest || targeted }

    var markState: MarkState {
        switch tone {
        case .rest, .done, .notice: .ruht
        case .working: .arbeitet
        case .needsYou: .offen
        case .failed: .fehler
        }
    }

    /// A small sign after the words, so the state does not depend on colour alone.
    var symbol: String? {
        switch tone {
        case .needsYou: "questionmark"
        case .done: "checkmark"
        case .failed: "exclamationmark"
        case .notice(let symbol): symbol
        case .rest, .working: nil
        }
    }

    /// What the island tells now (`IslandActivity`) in words. `names`: the closed island may name a file, a search, an
    /// event or a notice; otherwise it only says what kind of thing happens, because anyone may be looking at the screen.
    @MainActor
    static func current(chat: ChatModel, setup: SetupModel, questions: Int, flash: ChatModel.Unseen?, targeted: Bool,
                        activities: IslandActivities = .shared, now: Date = Date()) -> IslandStatus {
        words(for: IslandActivity.current(facts(chat: chat, setup: setup, questions: questions, flash: flash, targeted: targeted, activities: activities), now: now),
              chat: chat, names: activities.namesWhenClosed)
    }

    @MainActor
    static func facts(chat: ChatModel, setup: SetupModel, questions: Int, flash: ChatModel.Unseen?, targeted: Bool,
                      activities: IslandActivities) -> IslandActivity.Facts {
        var facts = IslandActivity.Facts()
        facts.dragged = targeted
        facts.questions = questions
        facts.listening = VoiceInputModel.shared.isListening
        facts.answering = chat.isAnswering
        facts.ended = flash.map { $0 == .failed ? .failed : .well }
        facts.converting = chat.isMakingPDF
        if !setup.usesOnlineAI && !setup.usesLocalServer {
            facts.setup = switch setup.state {
            case .preparing: .preparing
            case .downloading(let progress, _): .downloading(progress)
            case .askDownload, .failed: .needed
            case .ready: nil
            }
        }
        facts.ready = setup.justBecameReady
        facts.events = activities.events
        facts.settledEvents = activities.settledEvents
        // Moved or deleted meanwhile: nothing to offer any more.
        facts.file = activities.file.flatMap { FileManager.default.fileExists(atPath: $0.url.path) ? $0 : nil }
        return facts
    }

    @MainActor
    static func words(for activity: IslandActivity?, chat: ChatModel, names: Bool) -> IslandStatus {
        switch activity {
        case nil: return .rest
        case .dragged: return IslandStatus(tone: .working, label: T("Drop something on me!", table: "App"), targeted: true)
        case .question: return IslandStatus(tone: .needsYou, label: T("Pippa has a question", table: "Island"))
        case .listening: return IslandStatus(tone: .working, label: T("Listening…", table: "Island"))
        case .event(let event, let minutes):
            let when = minutes == 0 ? T("now", table: "Island") : T("in %lld min", table: "Island", minutes)
            let label = names && !event.title.isEmpty ? "\(event.title) · \(when)"
                : minutes == 0 ? T("Your event has started", table: "Island") : T("Event in %lld min", table: "Island", minutes)
            return IslandStatus(tone: .notice("calendar"), label: label)
        case .answer:
            // The whole sentence about the online AI's limit stands in the open island; the wing has room for the countdown.
            if let wait = chat.retryWait {
                return IslandStatus(tone: .working, label: wait.rateLimit ? T("Continuing in %lld s", table: "Island", wait.seconds)
                                    : T("Trying again in %lld s", table: "Island", wait.seconds))
            }
            if let step = chat.answering?.messages.last?.steps.last(where: { !$0.done }) {
                return IslandStatus(tone: .working, label: names ? step.label : T("Working on it…", table: "Island"))
            }
            if chat.isWriting { return IslandStatus(tone: .working, label: T("Writing…", table: "App"), writing: true) }
            return IslandStatus(tone: .working, label: chat.startingAI ? T("Starting my AI…", table: "App") : T("Thinking…", table: "App"))
        case .ended(let failed):
            return failed ? IslandStatus(tone: .failed, label: T("That didn’t work", table: "App"))
                : IslandStatus(tone: .done, label: T("Your answer is ready", table: "App"))
        case .conversion: return IslandStatus(tone: .working, label: T("Making one PDF…", table: "App"))
        case .download(let progress):
            return IslandStatus(tone: .working, label: T("Loading my AI · %lld %%", table: "App", Int(progress * 100)), progress: progress)
        case .preparing: return IslandStatus(tone: .working, label: T("Getting ready…", table: "App"))
        case .setup: return IslandStatus(tone: .needsYou, label: T("Set up my AI", table: "App"))
        case .file(let url):
            return IslandStatus(tone: .notice("doc.fill"), label: names ? url.lastPathComponent : T("Your file is ready", table: "Island"))
        case .ready: return IslandStatus(tone: .done, label: T("Pippa is ready", table: "App"))
        case .notice(let title):
            return IslandStatus(tone: .notice("tray.fill"), label: names ? title : T("Something for you", table: "Island"))
        }
    }

    // MARK: Compact size

    /// The wing's one font, SF Pro Rounded with tabular digits: it both measures the wing and draws its line, so the
    /// measured width is the drawn one.
    nonisolated(unsafe) static let font: NSFont = {
        let base = NSFont.systemFont(ofSize: 12, weight: .semibold)
        let rounded = base.fontDescriptor.withDesign(.rounded) ?? base.fontDescriptor
        let tabular = rounded.addingAttributes([.featureSettings: [[NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType,
                                                                     .selectorIdentifier: kMonospacedNumbersSelector]]])
        return NSFont(descriptor: tabular, size: 12) ?? base
    }()
    static let markSize: CGFloat = 18

    private var labelWidth: CGFloat {
        ceil((label as NSString).size(withAttributes: [.font: Self.font]).width)
    }
    /// The sign or the progress ring after the words.
    private var trailerWidth: CGFloat { symbol != nil || progress != nil ? 18 : 0 }

    /// At the notch: one wing's width. The mark sits in the left wing, the line in the right one; both are equally
    /// wide so the island stays centred on the camera.
    /// Left of the housing: mark, line, and a gap before the housing.
    var wingWidth: CGFloat { IslandStyle.wingInset + Self.markSize + IslandStyle.wingGap + labelWidth + trailerWidth + IslandStyle.wingGap }

    /// Under the menu bar: the whole capsule.
    var capsuleWidth: CGFloat { 12 + labelWidth + trailerWidth + 12 }
}

/// Island colours and measures. The island is always dark: black like the camera housing, white type in three steps.
enum IslandStyle {
    static let primary = 0.95
    static let secondary = 0.56
    static let tertiary = 0.32
    /// Faint words on the island's black, readable (at least 4.5:1) while “Increase contrast” is on.
    @MainActor static func faint(_ opacity: Double) -> Double {
        NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 0.66 : opacity
    }
    /// From the housing to the line in the right wing, and from the outer edge to the mark.
    static let wingGap: CGFloat = 8
    static let wingInset: CGFloat = 12
    /// Between the panel's edges and everything in it.
    static let padding: CGFloat = 16
    /// Between blocks: what she says, the question, the field row.
    static let gap: CGFloat = 12
    /// Between buttons, and between the lines of a question.
    static let buttonGap: CGFloat = 8
    /// Inner wells (the question field, the drop tray); the panel's own corners are `IslandGeometry.cornerRadius`.
    static let wellRadius: CGFloat = 12
    /// Capsule buttons and the field beside them.
    static let controlHeight: CGFloat = 28
    /// The question field, with its buttons inside.
    static let fieldHeight: CGFloat = 32
    /// At the notch, between the menu bar row (mark and name) and the panel's content.
    static let notchTop: CGFloat = 6
    /// How far a new step rises into place.
    static let rise: CGFloat = 4
}
