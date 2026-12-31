import CryptoKit
import Foundation

// Tasks: what the person asked Pippa to bring to an end, apart from the chat (docs/tasks.md). A task says what is to be
// done and what it may do; a run is one time it is carried out, in a Pi session of its own; a step is one call in a run
// that changes something. All three live in one SQLite file (TaskStore.swift).

/// The AI a task belongs to. It is chosen when the task is made and never changes by itself: when it cannot be reached or
/// is no longer allowed, the task waits and says so.
public enum TaskAI: Codable, Sendable, Equatable {
    /// The AI on this Mac, Pippa's own or the person's model server.
    case thisMac
    /// One online AI as it was verified when the task was made: its model or saved connection, and the recipient behind it.
    case online(ShareDestination, model: PiModelSelection?, connection: UUID?)

    /// The AI that answers in `settings` now. `nil`: an online AI without Mac access. It has none of the tools a task needs.
    public init?(_ settings: InferenceSettings) {
        guard settings.usesOnlineAI else { self = .thisMac; return }
        guard let allowed = settings.macAccess else { return nil }
        if let model = settings.activePiModel {
            guard allowed.key == ShareDestination(model).key else { return nil }
            self = .online(allowed, model: model, connection: nil)
        } else if let connection = PiOnlineProvider.activeConnection(settings), allowed.key == ShareDestination(connection).key {
            self = .online(allowed, model: nil, connection: connection.id)
        } else { return nil }
    }

    /// `settings` with this AI answering, whatever the chat uses. Permissions stay as they are now, so what the person took
    /// back is gone for the task too. `nil`: this AI is no longer set up or no longer has Mac access.
    public func applied(to settings: InferenceSettings) -> InferenceSettings? {
        switch self {
        case .thisMac: return settings.onThisMac()
        case .online(let destination, let model, let connection):
            guard settings.allowsMacAccess(destination) else { return nil }
            var pinned = settings
            if let model {
                pinned.piModel = model
            } else {
                guard let saved = settings.connection, saved.id == connection else { return nil }
                pinned.piModel = nil; pinned.subscriptionModel = nil; pinned.policy = .customAlways
            }
            return pinned
        }
    }
}

public struct PippaTask: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public var title: String
    /// What the person wants, in words Pi gets as they are.
    public var goal: String
    /// How one can tell that it is done. `nil`: the goal says it.
    public var doneWhen: String?
    /// `false`: reading only. `true`: also what can be undone, as in the chat. What leaves the Mac or is final asks either way.
    public var mayChange: Bool
    public var ai: TaskAI
    /// Done by Swift instead of an AI. `nil`: Pi works on `goal`.
    public var prepares: TaskPrepared?
    /// What starts it instead of the person. `nil`: it was started once, when it was made.
    public var trigger: TaskTrigger?
    /// No notice when it is done; it stands in For You.
    public var isSilent: Bool?
    /// The conversation it was asked for in.
    public var conversation: String?
    /// Saved facts the person left out of that conversation, by digest. They stay out here too.
    public var without: [String]?
    /// That conversation had read WhatsApp chats, so its title and goal may hold some of them.
    public var chats: Bool?
    /// The websites the person allowed on the card that started it, as exact hosts. Every other one is a question of the run.
    public var sites: [String]?
    public let created: Date
    public var updated: Date
    /// The person chose when it starts, so what it brings may also come in the quiet hours.
    public var startsAtChosenTime: Bool { if case .time? = trigger?.source { true } else { false } }
    var isComplete: Bool { !title.isEmpty && goal.utf8.count <= 16_384 && (goal.contains { !$0.isWhitespace } || prepares != nil && prepares != .question) }

    /// Pippa's browser is only for work the person started once: what starts by itself again has nobody who expects a question.
    public var browses: Bool { trigger == nil && prepares == nil }

    public var restsOnChats: Bool { chats == true || readsChats }
    var readsChats: Bool { if case .tool(PippaMCPWhatsAppTool.name, _)? = trigger?.source { true } else { false } }
    /// What the AI on this Mac wrote may rest on anything it may read here (on chats for certain: `TaskRun.chats`). No online AI gets it.
    var resultStaysHere: Bool { ai == .thisMac && (prepares == nil || readsChats) }
    var isOnline: Bool { ai != .thisMac && prepares == nil }

    public init(id: UUID = UUID(), title: String, goal: String, doneWhen: String? = nil, mayChange: Bool, ai: TaskAI, prepares: TaskPrepared? = nil,
                trigger: TaskTrigger? = nil, sites: [String]? = nil, conversation: String? = nil, created: Date = Date()) {
        self.sites = sites
        self.id = id; self.title = title; self.goal = goal; self.doneWhen = doneWhen; self.mayChange = mayChange; self.ai = ai; self.prepares = prepares; self.trigger = trigger
        self.conversation = conversation; self.created = created; self.updated = created
    }
}

public struct TaskRun: Codable, Sendable, Equatable, Identifiable {
    public enum State: String, Codable, Sendable {
        case queued, working
        /// Goes on by itself at `wake`.
        case waiting
        /// Goes on after the person's answer to `question`.
        case needsYou
        case done, stopped
        public var isFinal: Bool { self == .done || self == .stopped }
    }
    /// Why a waiting run waits.
    /// `browser`: as many tasks as may have a page open have one.
    public enum Wait: String, Codable, Sendable { case ai, event, browser }
    /// How a wait for something ended.
    public enum Arrival: String, Codable, Sendable { case news, time, nothing }

    /// Also the id under which the run journal keeps its changes, and the name of its Pi session.
    public let id: UUID
    public let taskID: UUID
    /// What started it. A task runs once per event.
    public let event: String
    /// The new entries that set it off (`TaskEntry.content`), as many as fit, and how many there were.
    public internal(set) var entries: [String]?
    public internal(set) var entryCount: Int?
    /// It holds something from WhatsApp chats, so nothing of it ever goes to an online AI, whatever becomes of the task or the setting.
    public internal(set) var chats: Bool?
    /// Websites the person allowed while it ran, beside `PippaTask.sites`.
    public internal(set) var sites: [String]?
    /// Websites where the person said they are done with a sign-in or a check.
    public internal(set) var signedIn: [String]?
    /// The page it was on when it last asked, to load again after a restart.
    public internal(set) var page: String?
    public internal(set) var state: State
    public internal(set) var wait: Wait?
    public internal(set) var wake: Date?
    /// What it waits for in the middle of its work (`task_wait`), and where that stands.
    public internal(set) var awaits: TaskTrigger?
    var awaited: TaskWatch?
    /// For Pi's next message. Cleared when a turn has taken it.
    public internal(set) var arrival: Arrival?
    public internal(set) var question: TaskQuestion?
    /// What the person answered, for Pi's next message. Cleared when a turn has taken it.
    public internal(set) var answer: TaskAnswer?
    public internal(set) var result: String?
    /// The person has seen its question or its result.
    public internal(set) var seen: Bool
    /// Turns that ended or broke off without a finished step, a question or a result.
    public internal(set) var stalls: Int
    /// Turns since the person last had a say.
    public internal(set) var turns: Int
    /// Attempts in a row in which its AI could not be reached.
    public internal(set) var failures: Int
    /// The last turn broke off (crash, quit): its last calls may or may not have taken effect.
    public internal(set) var interrupted: Bool
    /// Pi has a session for it already.
    public internal(set) var begun: Bool
    public let created: Date
    public internal(set) var updated: Date
    public internal(set) var ended: Date?
    var token: UUID?
    var process: UUID?

    /// `state` and the rest: only for a sample window; a real run starts queued.
    public init(task: UUID, event: String, state: State = .queued, wait: Wait? = nil, wake: Date? = nil, question: TaskQuestion? = nil, awaits: TaskTrigger? = nil,
                result: String? = nil, entries: [String]? = nil, now: Date = Date()) {
        self.awaits = awaits; self.entries = entries; entryCount = entries?.count
        id = UUID(); taskID = task; self.event = event; self.state = state; self.wait = wait; self.wake = wake; self.question = question; self.result = result
        seen = true; stalls = 0; turns = 0; failures = 0; interrupted = false; begun = false
        created = now; updated = now; ended = state.isFinal ? now : nil
    }
}

/// What a run waits for the person to answer. It outlives the process: nothing of it is only in memory.
public struct TaskQuestion: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: Codable, Sendable, Equatable {
        /// A call that needs a yes on its card. After the yes Pippa makes exactly this call herself.
        case call(key: String)
        /// A question of one of Pi's extensions; `key` stands for its exact words.
        case pi(key: String, method: String)
        /// It does not get further by itself.
        case stuck
        /// The page in its tab is the person's: to sign in, to pass a check, or because they are using it (`hand`).
        case page(Turn)
        public enum Turn: String, Codable, Sendable { case signIn, hand }
    }
    public var id: UUID
    public var kind: Kind
    public var title: String
    public var message: String
    /// Choices for a `select`; the labels of no and yes for a yes-or-no question that names them.
    public var options: [String]
    /// Whether the person can answer in their own words.
    public var takesText: Bool
    /// How long a yes to one of Pi's questions holds, for its button (`PiUIRequest.Lasting`). `nil`: this once.
    public var lasting: String?
    /// The page it is about, for the button that shows the task's tab.
    public var page: String?
    public var asked: Date
    public init(id: UUID = UUID(), kind: Kind, title: String, message: String = "", options: [String] = [], takesText: Bool = false, lasting: String? = nil, page: String? = nil, asked: Date = Date()) {
        self.page = page
        self.id = id; self.kind = kind; self.title = title; self.message = message; self.options = options
        self.takesText = takesText; self.lasting = lasting; self.asked = asked
    }
    public var isYesNo: Bool {
        switch kind {
        case .call: true
        case .pi(_, let method): method == "confirm"
        case .stuck, .page: false
        }
    }
}

public struct TaskAnswer: Codable, Sendable, Equatable {
    public enum Reply: Codable, Sendable, Equatable { case yes, no, text(String) }
    public var question: TaskQuestion
    public var reply: Reply
}

/// One call in a run that changes something, kept from before it is made until its result is known, so that a run that
/// starts again never makes it a second time.
public struct TaskStep: Codable, Sendable, Equatable {
    public enum State: String, Codable, Sendable {
        /// Waits for the yes on its card.
        case asking
        /// The person said yes to `card`; not made yet.
        case allowed
        case started, finished
        /// Pippa ended while it was being made.
        case unclear
    }
    public var key: String
    public var tool: String
    /// JSON object with sorted keys.
    public var arguments: String
    public var state: State
    /// Stands for the exact content of the card the person saw.
    public var card: String?
    /// What the tool answered.
    public var result: String?
    /// For Pi, instead of `arguments`: the card of a step in the browser, without the numbers of the Vault.
    public var note: String?
    public var started: Date

    /// The call that is being made now, for the rows it writes in the run journal.
    @TaskLocal static var current: String?
    /// A spent yes to one of Pi's questions (`TaskStore.useYes`), no call of Pippa's tools.
    var isYes: Bool { tool == "confirm" }

    /// The card asked whether to make a call again that may have been made before.
    static let repeatCard = "again:"
    var isRepeat: Bool { card?.hasPrefix(Self.repeatCard) == true }
    static let declined = #"{"done":false,"status":"declined","dispatched":false,"next":"The person said no. Nothing happened. Do not try another way."}"#
    static let settledByPerson = #"{"done":false,"status":"unclear","next":"This may have happened before Pippa was interrupted; the person was asked. Do not repeat it."}"#

    /// The same tool with the same arguments, whatever their order.
    public static func key(_ tool: String, _ arguments: String) -> String { digest(tool + "\n" + arguments) }
    public static func canonical(_ arguments: [String: Any]) -> String {
        (try? JSONSerialization.data(withJSONObject: arguments, options: [.sortedKeys, .withoutEscapingSlashes])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
    public static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// Proof that a caller still owns a run. Every change of a working run needs it; Stop, an answer or a new start make it worthless.
public struct TaskClaim: Sendable, Equatable {
    public let run: UUID
    let token: UUID
}

public struct TaskOverview: Sendable, Equatable, Identifiable {
    public var task: PippaTask
    /// Newest first.
    public var runs: [TaskRun]
    /// Where its trigger stands. `nil`: it has none, or its trigger is over.
    public var watch: TaskWatch?
    public var id: UUID { task.id }
    public var latest: TaskRun? { runs.first }
    public init(task: PippaTask, runs: [TaskRun], watch: TaskWatch? = nil) { self.task = task; self.runs = runs; self.watch = watch }
}
